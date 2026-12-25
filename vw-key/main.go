// vw-key turns a memorised password into a post-quantum age key pair, and
// encrypts/decrypts Vaultwarden backups with it.
//
// Recipe (changing ANY of these gives a different key; never change them for
// an existing backup set — make a new versioned salt instead):
//
//	seed     = Argon2id(password, salt, time=4, memory=1 GiB, threads=4, length=32)
//	identity = bech32("AGE-SECRET-KEY-PQ-", seed)   // age v1.4.0, ML-KEM-768 + X25519
//	public   = age.ParseHybridIdentity(identity).Recipient()
//
// The private key only exists in this process's memory. It is never written
// to disk, and only printed by the "identity" command, which refuses to print
// to a terminal.
//
// Commands:
//
//	vw-key recipient                ask for the password twice, print the public key (age1pq1...)
//	vw-key encrypt <age1pq1...>     encrypt stdin to stdout (no password needed)
//	vw-key decrypt                  ask for the password, decrypt stdin to stdout
//	vw-key identity                 ask for the password, print the private key to a pipe
//	vw-key selftest                 run the recipe on a fixed test password and round-trip
package main

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"os"

	"filippo.io/age"
	"golang.org/x/crypto/argon2"
	"golang.org/x/term"

	"github.com/JackBeStrong/vw-restore/vw-key/bech32"
)

const (
	// 16 random bytes (hex) from /dev/urandom, generated once on 2026-12-25.
	// Not secret, but it must never change: it is part of the key.
	salt       = "c76afd8ad9a71006e1a45ed5cb2cc831"
	argonTime  = 4
	argonMemKB = 1024 * 1024 // 1 GiB
	argonLanes = 4
	seedLen    = 32

	// Fixed, NOT secret test input. testRecipient is pinned after the first
	// build; while it is empty, selftest prints the result instead.
	testPassword  = "vw-restore selftest password - not a real secret"
	testRecipient = "age1pq16qypj8strtav2cn6jgfd4dxxlr4fzt7sjjy5v9j6gzh0h3amcekxwdkfcy5scxnr2azwkdpyqgssxfa8xc4wg4n3qsu0re60jj3nn99qgups5sr0fwlj9fd0uhp59rs4yenacdft5wywfczutx2j8kecsrvng5m8628z9pq42j2nmsl8w44cxlf34zssls2x2ltz375u8hcu08jmjsal2upc7c7tluln2ragjav4xrr2rcnxj2qhqj4kzxfvgnq02e9wpwdmqt24qfkcpxmf2r4fgq2h5f64sdvsrasggqmqd93e8jvmr5k9at4z9k8efna92s7jnf6uwzyecaef8yyzjfrlrscczdfr2ly9kwmtytrgzd4jpfgyfjfhu6ee4zjquvsxvrk5rqe90ytgvspw69xv2de643nnkcgrhdeq8aq6hcrxqtcqwv78chn7zz7guwqd5kyxypg8h4h5p0zlkym4usv7acnhuyjv4tuuxs05cedkf49809mrvpjcja9khjy7rs6w5sf4cvvua5he9mp9ckswk5ez3ja3ac7yeqnyfcc3g6df26fxy2prk8ytdqapz9nmyrusmqa27wu887jveemf8pgwxqz68svcmeeylmfssjetwgkugt6w2yqtp3u637rj4g085q9d2274wjsxwkgq9dtt6d53eqmczthvzkjg4wcf2xwznsq937v8nrsllq2un3qgn839da2u8h5t3ntkveq8m39y3agt37jkd5uyk0zxysmc9gnfr8s4x3mhgd638nq8p2arhutn28vrnuwcsgtvep4f5g0z7c9e2533fxf6vcstz2qx2ens9zr2u33392d44qtnxajalpqa73n2255j0qw3xwegq96vdgd29ex980f8qf3fxp5hjc87ev46gwcr4yuhwh7ezekpxlpklrzl535j76pzh9qxgze7ya5yhfmrxp5tq566gne4hx4q9n2z2fmqmwwf6qvm3jqxgujvcpq99f3275gav544nkff8fnqrg2wc3dankgsed2mdlyj3zwm83nmhqyxyzmdysvt4rhns4dchzcemye75aacvvzxg94n8rekvs7tjg05fxr3v69n9l2ks5z8er55429dm4kyplm86z7nrt49qvnsqyhaxfysp9yjc8fepsj9nn236pvg2746yfj9tl385pdd9v0nryxx85yswa6zx6pxztpastgsq9yf4my7tvt92sey9gxstyqe7wl2h96vr2j657tgxmgn0tnxjk65enxz2vd2yrahjxxzkxcgryfdxejckk3jrv7qqkc5yef9gkk9vxahclsj2wkkfmvzcj0mgdhs9x9nkhyxs3pm38n6xdtrf3jm6cuzx4uugm4ecesxt8uvg5fh0qf56cgjsuj6dskuyuzqxuqerw47q4y9mc9nnk0rxa74htxmr3e0gwy8g8desshz39sd0vvhk52yr52tj62s2hhmg0tk7chrfqvgyqqunnfmfrpycmgf2mr6r5vpp9jr4ms2qhuk2pm6xactx7fxad564kap83mhc7hz8dc92x68w6curgx35ts8s3ha7965raeqadyyuqgccqeljhtdy5k0ajtktzwxu9dg2tsf5mhxnxld39pzjuep25huetcsdgtw2flhwurfmfr9tnask567kz82u2c0hecjl03y6x8njdawttsfqrpjazc9d8mx67r2te3kgt68tj9hy5znf5ecf464rwevg7ccq2mnvcrmtfts5zhmke0u08ledx5k7xrhw92snahg3nfmzftvjxc6uwp04dez3faex6rk9dgqeglslwzhpejpctez8qx74f62kkx2hlgaftfgj5gy5t6my330dm9tl8eajm7tfhshg9nfe0se8csq4gxpqenyfg350gjj335pjxws0y2ka2hnxnp7gykapwhds0yz9fx4d5pk6ftz"
)

func main() {
	if len(os.Args) < 2 {
		usage()
	}
	var err error
	switch {
	case os.Args[1] == "recipient" && len(os.Args) == 2:
		err = cmdRecipient()
	case os.Args[1] == "encrypt" && len(os.Args) == 3:
		err = cmdEncrypt(os.Args[2])
	case os.Args[1] == "decrypt" && len(os.Args) == 2:
		err = cmdDecrypt()
	case os.Args[1] == "identity" && len(os.Args) == 2:
		err = cmdIdentity()
	case os.Args[1] == "selftest" && len(os.Args) == 2:
		err = cmdSelftest()
	default:
		usage()
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "vw-key:", err)
		os.Exit(1)
	}
}

func usage() {
	fmt.Fprintln(os.Stderr, `usage:
  vw-key recipient
  vw-key encrypt <age1pq1...>  < in > out
  vw-key decrypt               < in > out
  vw-key identity              | age-keygen -y
  vw-key selftest`)
	os.Exit(2)
}

// identityFromPassword runs the fixed recipe and wipes its copy of the seed.
func identityFromPassword(password []byte) (*age.HybridIdentity, error) {
	seed := argon2.IDKey(password, []byte(salt), argonTime, argonMemKB, argonLanes, seedLen)
	defer clear(seed)
	s, err := bech32.Encode("AGE-SECRET-KEY-PQ-", seed)
	if err != nil {
		return nil, err
	}
	return age.ParseHybridIdentity(s)
}

// readPassword reads from the terminal (/dev/tty) without echo, never from
// stdin, so stdin stays free for the file being decrypted and a password can't
// be piped in by accident.
func readPassword(prompt string) ([]byte, error) {
	tty, err := os.OpenFile("/dev/tty", os.O_RDWR, 0)
	if err != nil {
		return nil, fmt.Errorf("a terminal is needed to type the password: %v", err)
	}
	defer tty.Close()
	fmt.Fprint(tty, prompt)
	p, err := term.ReadPassword(int(tty.Fd()))
	fmt.Fprintln(tty)
	if err != nil {
		return nil, err
	}
	if len(p) == 0 {
		return nil, errors.New("empty password")
	}
	return p, nil
}

func deriveFromPrompt(confirm bool) (*age.HybridIdentity, error) {
	p, err := readPassword("Master password: ")
	if err != nil {
		return nil, err
	}
	defer clear(p)
	if confirm {
		p2, err := readPassword("Again: ")
		if err != nil {
			return nil, err
		}
		defer clear(p2)
		if !bytes.Equal(p, p2) {
			return nil, errors.New("passwords do not match")
		}
	}
	fmt.Fprintln(os.Stderr, "deriving key (Argon2id, 1 GiB, a few seconds)...")
	return identityFromPassword(p)
}

func cmdRecipient() error {
	id, err := deriveFromPrompt(true)
	if err != nil {
		return err
	}
	fmt.Println(id.Recipient().String())
	return nil
}

func cmdEncrypt(recipient string) error {
	r, err := age.ParseHybridRecipient(recipient)
	if err != nil {
		return err
	}
	w, err := age.Encrypt(os.Stdout, r)
	if err != nil {
		return err
	}
	if _, err := io.Copy(w, os.Stdin); err != nil {
		return err
	}
	return w.Close()
}

func cmdDecrypt() error {
	id, err := deriveFromPrompt(false)
	if err != nil {
		return err
	}
	r, err := age.Decrypt(os.Stdin, id)
	if err != nil {
		if errors.As(err, new(*age.NoIdentityMatchError)) {
			return errors.New("wrong password (or the file was not encrypted to this key)")
		}
		return err
	}
	_, err = io.Copy(os.Stdout, r)
	return err
}

func cmdIdentity() error {
	if term.IsTerminal(int(os.Stdout.Fd())) {
		return errors.New("refusing to print the private key to a terminal; pipe it, e.g. into age-keygen -y")
	}
	id, err := deriveFromPrompt(false)
	if err != nil {
		return err
	}
	fmt.Println(id.String())
	return nil
}

func cmdSelftest() error {
	id, err := identityFromPassword([]byte(testPassword))
	if err != nil {
		return err
	}
	got := id.Recipient().String()

	var buf bytes.Buffer
	w, err := age.Encrypt(&buf, id.Recipient())
	if err != nil {
		return err
	}
	if _, err := io.WriteString(w, "selftest"); err != nil {
		return err
	}
	if err := w.Close(); err != nil {
		return err
	}
	r, err := age.Decrypt(&buf, id)
	if err != nil {
		return fmt.Errorf("round trip failed: %v", err)
	}
	out, err := io.ReadAll(r)
	if err != nil || string(out) != "selftest" {
		return errors.New("round trip returned wrong data")
	}

	if testRecipient == "" {
		fmt.Println("round trip OK; test vector not pinned yet. Test recipient:")
		fmt.Println(got)
		return nil
	}
	if got != testRecipient {
		return fmt.Errorf("test vector MISMATCH, got %s", got)
	}
	fmt.Println("selftest OK (test vector + round trip)")
	return nil
}
