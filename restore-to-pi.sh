#!/usr/bin/env bash
# Restore a working Vaultwarden on the Orange Pi from an encrypted backup.
# Run this on your PC. You type: the master password (here) and the Orange Pi
# sudo password (over SSH). Nothing else.
#
#   bash restore-to-pi.sh --test   [--host user@ip] [backup.tar.xz.age]
#   bash restore-to-pi.sh --cleanup-test [--host user@ip]
#   bash restore-to-pi.sh          [--host user@ip] [backup.tar.xz.age]   # REAL restore
#
# --test   Restores into /home/jack/vw-data-restoretest and starts a second
#          container "vaultwarden-restoretest" on 127.0.0.1:8090 of the Pi,
#          with HTTPS (throwaway self-signed certificate) and its domain set
#          to https://localhost:8090 in the TEST copy of config.json only.
#          The live Vaultwarden is not touched. Check it with
#            ssh -L 8090:127.0.0.1:8090 <host>   then open https://localhost:8090
#          (accept the certificate warning).
# real     Stops "vaultwarden", moves /home/jack/vw-data aside to
#          vw-data.before-restore-<time> (never deleted), puts the restored data
#          in its place and starts "vaultwarden" on port 8083 with the usual settings.
#
# Backup file: if none is given, the newest *_backup.tar.xz.age is taken from
# the NAS through the Pi's mount. If the NAS is gone, download one from
# Dropbox and pass it as the last argument.
#
# Where the decrypted data lives: only in RAM (/dev/shm) on the PC and on the
# Pi until it is moved into the data folder. Both RAM copies are deleted at the end.
set -euo pipefail
umask 077

HOST=jack@192.168.1.198
NAS_DIR=/mnt/nas/datastore/GoogleDrive/bitwarden-backup
MODE=real
FILE=

die() { echo "restore-to-pi.sh: $*" >&2; exit 1; }

while [ $# -gt 0 ]; do
  case $1 in
    --test) MODE=test ;;
    --cleanup-test) MODE=cleanup ;;
    --host) shift; HOST=${1:?--host needs user@ip} ;;
    -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
    -*) die "unknown option $1" ;;
    *) FILE=$1 ;;
  esac
  shift
done

here=$(cd "$(dirname "$0")" && pwd)

if [ "$MODE" = cleanup ]; then
  echo "Removing the test container and folder on $HOST (asks for sudo)..."
  ssh -t "$HOST" 'sudo sh -c "docker rm -f vaultwarden-restoretest >/dev/null 2>&1; rm -rf /home/jack/vw-data-restoretest; echo done"'
  exit 0
fi

ssh -o BatchMode=yes "$HOST" true 2>/dev/null \
  || die "can't SSH to $HOST with a key; check the address or pass --host user@ip"

work=$(mktemp -d /dev/shm/vw-restore.XXXXXX)
stage=/dev/shm/vw-restore-stage
cleanup() {
  rm -rf "$work"
  ssh "$HOST" "rm -rf $stage" 2>/dev/null || true
}
trap cleanup EXIT

# 1. Get the backup file.
if [ -z "$FILE" ]; then
  remote=$(ssh "$HOST" "ls -1 $NAS_DIR/*_backup.tar.xz.age 2>/dev/null | sort | tail -n 1") || true
  [ -n "$remote" ] || die "no *_backup.tar.xz.age found on $HOST:$NAS_DIR (NAS not mounted?). Download one from Dropbox and pass it as an argument."
  echo "Newest backup on the NAS: $(basename "$remote")"
  scp -q "$HOST:$remote" "$work/"
  FILE=$work/$(basename "$remote")
fi
[ -f "$FILE" ] || die "backup file not found: $FILE"

# 2. Decrypt into RAM on this PC (asks for the master password).
bash "$here/restore.sh" "$FILE" "$work/data"
[ -f "$work/data/db.sqlite3" ] || die "restored data has no db.sqlite3"

# 3. Copy the data and the installer into RAM on the Pi (as the normal user).
ssh "$HOST" "rm -rf $stage && mkdir -m 700 $stage $stage/data"
tar -C "$work/data" -cf - . | ssh "$HOST" "tar -C $stage/data -xf -"
cat > "$work/install.sh" <<'INSTALL'
#!/usr/bin/env bash
# Runs on the Pi as root. $1 = test|real, $2 = staging folder.
set -euo pipefail
mode=$1 stage=$2
die() { echo "install: $*" >&2; exit 1; }
command -v docker >/dev/null || die "docker is not installed on this machine"
[ -f "$stage/data/db.sqlite3" ] || die "no restored data in $stage"

wait_alive() { # url
  for _ in $(seq 1 30); do
    if curl -fsSk "$1/alive" >/dev/null 2>&1; then return 0; fi
    sleep 1
  done
  return 1
}

if [ "$mode" = test ]; then
  dir=/home/jack/vw-data-restoretest
  name=vaultwarden-restoretest
  docker inspect "$name" >/dev/null 2>&1 && die "$name already exists; run --cleanup-test first"
  [ -e "$dir" ] && die "$dir already exists; run --cleanup-test first"
  command -v openssl >/dev/null || die "openssl is needed for the test certificate"
  command -v jq >/dev/null || die "jq is needed to edit the test config.json"
  # Same image as the live container if there is one, so the test uses the same version.
  image=$(docker inspect -f '{{.Image}}' vaultwarden 2>/dev/null || echo vaultwarden/server:latest)
  mv "$stage/data" "$dir"
  # TEST copy only: point its domain at the tunnel, so the web vault never
  # talks to the live server. config.json overrides environment variables.
  if [ -f "$dir/config.json" ]; then
    jq '.domain = "https://localhost:8090"' "$dir/config.json" > "$dir/config.json.new"
    mv "$dir/config.json.new" "$dir/config.json"
  fi
  # Throwaway self-signed certificate; the web vault refuses plain http.
  mkdir -p "$dir/test-tls"
  openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=localhost \
    -addext subjectAltName=DNS:localhost \
    -keyout "$dir/test-tls/key.pem" -out "$dir/test-tls/cert.pem" 2>/dev/null
  docker run -d --name "$name" --restart no \
    -e TZ=Australia/Sydney -e ROCKET_PORT=8083 \
    -e ROCKET_TLS='{certs="/data/test-tls/cert.pem",key="/data/test-tls/key.pem"}' \
    -v "$dir/:/data/" -p 127.0.0.1:8090:8083 "$image" >/dev/null
  wait_alive https://127.0.0.1:8090 || { docker logs --tail 30 "$name"; die "test Vaultwarden did not come up"; }
  echo
  echo "TEST Vaultwarden is running on the Pi at 127.0.0.1:8090 (live one untouched)."
  echo "From your PC:  ssh -L 8090:127.0.0.1:8090 <pi>"
  echo "Then open:     https://localhost:8090   (accept the self-signed certificate warning)"
  echo "Afterwards:    bash restore-to-pi.sh --cleanup-test"
  exit 0
fi

# REAL restore
echo
echo "REAL RESTORE: this stops the live Vaultwarden and replaces /home/jack/vw-data."
echo "The current folder is kept as /home/jack/vw-data.before-restore-<time>."
read -r -p "Type RESTORE to continue: " ok
[ "$ok" = RESTORE ] || die "cancelled"

image=vaultwarden/server:latest
if docker inspect vaultwarden >/dev/null 2>&1; then
  docker stop vaultwarden >/dev/null || true
  docker rm vaultwarden >/dev/null
else
  docker pull -q "$image" >/dev/null
fi
if [ -e /home/jack/vw-data ]; then
  old=/home/jack/vw-data.before-restore-$(date +%Y%m%d-%H%M%S)
  mv /home/jack/vw-data "$old"
  echo "old data kept in $old"
fi
mv "$stage/data" /home/jack/vw-data
chown jack:jack /home/jack/vw-data
# Same settings as orange-pi/setup-notes.txt. ADMIN_TOKEN comes from the restored config.json.
docker run -d --name vaultwarden --restart unless-stopped \
  -e TZ=Australia/Sydney -e LOG_FILE=/data/vaultwarden.log -e ROCKET_PORT=8083 \
  -v /home/jack/vw-data/:/data/ -p 8083:8083 "$image" >/dev/null
wait_alive http://127.0.0.1:8083 || { docker logs --tail 30 vaultwarden; die "Vaultwarden did not come up"; }
echo
echo "Vaultwarden restored and running on port 8083."
echo "nginx, the TLS certificate and fail2ban are NOT part of the backup; see the server notes."
INSTALL
ssh "$HOST" "cat > $stage/install.sh" < "$work/install.sh"

# 4. Run the installer with sudo (asks for the Orange Pi sudo password).
echo "Installing on $HOST (mode: $MODE)..."
ssh -t "$HOST" "sudo bash $stage/install.sh $MODE $stage"
