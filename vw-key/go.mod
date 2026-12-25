module github.com/JackBeStrong/vw-restore/vw-key

// Every dependency is pinned to an exact version, identical to the go.mod of
// filippo.io/age v1.4.0, so vw-key is built from the same library code as the
// official age v1.4.0 release. go.sum holds the hash of each module and
// vendor/ holds their source for offline rebuilds. Never run "go get -u".

go 1.25.0

// Compiler used for the published binaries (Nobara/Fedora golang-1.26.11-2.fc44).
toolchain go1.26.11

require (
	filippo.io/age v1.4.0
	golang.org/x/crypto v0.55.0
	golang.org/x/term v0.45.0
)

require (
	filippo.io/hpke v0.4.0 // indirect
	golang.org/x/sys v0.47.0 // indirect
)
