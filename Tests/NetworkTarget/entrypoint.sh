#!/bin/sh
# 047: writes smb.conf for the profile ($1: nas | studio | vault, a second studio no test signs in to), creates its users, seeds its files, runs smbd.
set -eu
profile="${1:-nas}"

user() { # name password
    adduser -D -H "$1" 2>/dev/null || true
    printf '%s\n%s\n' "$2" "$2" | smbpasswd -a -s "$1" >/dev/null
}

global() { # extra global lines
    cat <<CONF
[global]
   server role = standalone server
   server min protocol = SMB2
   load printers = no
   disable spoolss = yes
   printcap name = /dev/null
   log file = /dev/stdout
$1
CONF
}

case "$profile" in
nas)
    user afm afm-dev-pass
    mkdir -p /shares/public /shares/lab /shares/media/Albums /shares/private
    printf 'Hello from the AFM dev NAS\n' > /shares/media/readme.txt
    printf 'track one\n' > /shares/media/Albums/one.txt
    head -c 65536 /dev/zero > /shares/media/zeros-64k.bin
    printf 'private\n' > /shares/private/secret.txt
    chown -R afm /shares
    chmod -R a+rwX /shares/public /shares/lab
    {
        global "   map to guest = Bad User
   guest account = afm"
        cat <<CONF
[public]
   path = /shares/public
   read only = no
   guest ok = yes
   force user = afm
[lab]
   path = /shares/lab
   read only = no
   guest ok = yes
   force user = afm
[media]
   path = /shares/media
   read only = yes
   guest ok = yes
[private]
   path = /shares/private
   read only = no
   valid users = afm
CONF
    } > /etc/samba/smb.conf
    ;;
studio|vault)
    user dev dev-pass
    mkdir -p /shares/work/Projects
    printf 'studio work\n' > /shares/work/Projects/plan.txt
    chown -R dev /shares
    {
        global "   map to guest = Never
   restrict anonymous = 2"
        cat <<CONF
[work]
   path = /shares/work
   read only = no
   valid users = dev
CONF
    } > /etc/samba/smb.conf
    ;;
*)
    echo "unknown profile: $profile" >&2
    exit 64
    ;;
esac

exec smbd --foreground --no-process-group --debug-stdout
