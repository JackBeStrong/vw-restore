# vw-restore

Restores my Vaultwarden backups with nothing but my master password.

Everything needed is in this repository, and nothing in it is secret: the
program, its full source, every dependency's source, and the recipe. It is
public on purpose, so it can be downloaded without logging in anywhere.

## How it works

```
master password
   │  Argon2id (fixed salt, 1 GiB, see "Recipe")
   ▼
32 bytes ── = age post-quantum private key (ML-KEM-768 + X25519, age v1.4.0)
                   │
                   ▼
            public key ── kept on the backup server; it can only lock
```

The backup server encrypts each backup to the public key. It holds no secret,
so even full control of the server can't open a backup. To restore, the same
password produces the same private key again. The private key is never stored
anywhere.

## Disaster restore: a working Vaultwarden on the Orange Pi

On a Linux PC on the home network, with SSH key access to the Pi:

```
bash restore-to-pi.sh --test     # optional rehearsal; the live Vaultwarden isn't touched
bash restore-to-pi.sh            # real restore
```

It takes the newest `*_backup.tar.xz.age` from the NAS through the Pi's mount,
or you pass a file (for example one downloaded from Dropbox) as the last
argument. You type the master password (decrypting happens on the PC, in RAM)
and the Pi's sudo password. In real mode you also type `RESTORE`. It stops the
`vaultwarden` container, keeps the old data as
`/home/jack/vw-data.before-restore-<time>` (never deleted), installs the
restored data and starts Vaultwarden on port 8083.

`--test` starts a second instance on the Pi at `127.0.0.1:8090`, using HTTPS
with a throwaway certificate and a test copy of `config.json` pointed at
`https://localhost:8090`. Check it with
`ssh -L 8090:127.0.0.1:8090 <pi>`, then open `https://localhost:8090`.
Remove it with `bash restore-to-pi.sh --cleanup-test`.

Only Vaultwarden's data is restored. nginx, the TLS certificate and fail2ban
are set up separately.

## Restore to a folder (Linux or macOS)

1. Get this repository, either with
   `git clone https://github.com/JackBeStrong/vw-restore.git` or by using
   GitHub's "Download ZIP".
2. Get a backup file, named `YYYY-MM-DD-HHMMSS_backup.tar.xz.age`. Copies are
   on the NAS (`datastore/GoogleDrive/bitwarden-backup/`) and in Dropbox.
3. Run:

   ```
   bash restore.sh 2027-01-01-072500_backup.tar.xz.age restored
   ```

   Type the master password when asked. Deriving the key takes a few seconds
   and needs about 1.1 GiB of free memory.

`restore.sh` checks the program's checksum and runs its self-test before it
asks for the password. It decrypts straight into `tar`, so the unencrypted
archive is never written to disk. It only creates the output folder if
everything succeeded. A wrong password prints `wrong password` and leaves
nothing behind.

`restored/` then holds the Vaultwarden data folder: the database, attachments,
sends, `config.json` and the `rsa_key` files. Treat it like the vault itself.

### Reading the passwords from a restored folder

Vault items stay encrypted with the master password, so you need a running
server plus a Bitwarden client:

```
docker run -d --name vw-restore -v "$PWD/restored:/data" -p 127.0.0.1:8080:80 vaultwarden/server:latest
```

Then open `http://localhost:8080` and log in. Browsers allow the web vault
over plain HTTP on `localhost`. If two-step login is turned on for the
account, you also need the second factor or its recovery code.

To put the data back on a real server: stop Vaultwarden, move its current data
folder aside, copy the contents of `restored/` into the data folder, and start
Vaultwarden again.

## Restore on Windows

Use `cmd.exe`, not PowerShell. PowerShell doesn't support `<`, and older
versions change binary output.

```
bin\vw-key-windows-amd64.exe decrypt < 2027-01-01-072500_backup.tar.xz.age > backup.tar.xz
tar -xf backup.tar.xz -C restored
del backup.tar.xz
```

If `tar` can't read `.xz`, use 7-Zip. Here the unencrypted archive does touch
the disk, so delete it afterwards. On ARM Windows, use
`vw-key-windows-arm64.exe`.

## Checking the programs

```
cd bin
sha256sum -c SHA256SUMS          # macOS: shasum -a 256 -c SHA256SUMS
./vw-key-linux-amd64 selftest    # must print: selftest OK (test vector + round trip)
```

The checksums sit in the same repository, so they only catch corruption, not a
swapped repository. For a stronger check, rebuild from source (see below) and
compare.

The self-test derives a key from a fixed, public test password and compares it
with a pinned public key (`testPassword` / `testRecipient` in `vw-key/main.go`).
Then it encrypts and decrypts a message. If the recipe or the code ever
changed, the self-test fails.

## Commands

| Command | What it does |
|---|---|
| `vw-key decrypt < in.age > out` | Asks for the password and decrypts |
| `vw-key encrypt <age1pq1…> < in > out.age` | Encrypts to a public key; no password needed. This runs on the backup server. |
| `vw-key recipient` | Asks for the password twice and prints the public key |
| `vw-key identity \| …` | Prints the private key, but only into a pipe, never to a terminal |
| `vw-key selftest` | Checks the recipe and a round trip |

Files from `vw-key` are standard age files. If this program ever stopped
working, the official `age` (v1.3 or later) can open them:
`vw-key identity | age -d -i - file.age`.

## Recipe

Changing **any** of these values gives a different key, and old backups won't
open with it.

| | |
|---|---|
| KDF | Argon2id, time 4, memory 1 GiB (1048576 KiB), threads 4, output 32 bytes |
| Salt | `c76afd8ad9a71006e1a45ed5cb2cc831` (16 random bytes as hex, used as text) |
| Private key | the 32 bytes, bech32 with prefix `AGE-SECRET-KEY-PQ-` |
| Key type | age v1.4.0 hybrid ML-KEM-768 + X25519 (`age1pq1…` public keys) |

## Setup (done once, on a trusted computer)

```
bin/vw-key-linux-amd64 recipient
```

It prints the public key, which goes into the backup script on the server.
**Don't commit the real public key to this repository.** Anyone who has it
plus this recipe could test password guesses offline without ever touching the
server.

If the master password changes, run `recipient` again and update the server.
Backups made before the change still need the old password.

## Building from source

`vw-key/vendor/` contains the source of every dependency, so no internet
connection is needed. Every version is pinned in `vw-key/go.mod`, with hashes
in `vw-key/go.sum`: age v1.4.0, hpke v0.4.0, x/crypto v0.55.0, x/term v0.45.0
and x/sys v0.47.0. These are the same versions age v1.4.0 itself uses.

```
cd vw-key
for t in linux/amd64 linux/arm64 darwin/amd64 darwin/arm64 windows/amd64 windows/arm64; do
  os=${t%/*}; arch=${t#*/}; ext=; [ "$os" = windows ] && ext=.exe
  CGO_ENABLED=0 GOOS=$os GOARCH=$arch go build -mod=vendor -trimpath -buildvcs=false \
    -ldflags='-s -w -buildid=' -o ../bin/vw-key-$os-$arch$ext .
done
cd ../bin && sha256sum vw-key-* > SHA256SUMS
```

You need Go 1.25 or later. The published binaries were built with Go 1.26.11
(Fedora's `golang-1.26.11-2.fc44`). A different Go version gives different
binary bytes, but the same keys. `vw-key/bech32/bech32.go` is a byte-identical
copy of age v1.4.0's `internal/bech32/bech32.go`, because Go doesn't allow
importing another module's internal package. Check it with
`diff vw-key/bech32/bech32.go vw-key/vendor/filippo.io/age/internal/bech32/bech32.go`.
