#!/usr/bin/env bash
# Local self-signed signing identity for Debug builds, so TCC grants survive rebuilds
# (openspec/changes/add-dev-signing/design.md D2, D3). Needs no Apple account, admin rights or GUI.
# Usage: Scripts/dev-signing.sh install|remove|identity <Debug|Release>
#   install            create or reuse the identity and append its keychain to the user search list
#   remove             take the keychain out of the search list, then delete it and its folder
#   identity <config>  print the identity's SHA-1 for Debug when installed; nothing otherwise
# Diagnostics go to stderr; only `identity` writes to stdout. The keychain password is never printed.
set -euo pipefail
umask 077

USAGE="usage: Scripts/dev-signing.sh install|remove|identity <Debug|Release>"
CN="Halo Local Development"
DIR=${HALO_DEV_SIGNING_DIR:-$HOME/Library/Developer/HaloDevSigning}
DIR=${DIR%/}
KC="$DIR/halo-dev.keychain-db"
PW_FILE="$DIR/keychain-password"
TMP=""
CREATING=0
CREATED_DIR=0

err() { echo "dev-signing: $*" >&2; }
die() {
    err "$*"
    exit 1
}
usage() {
    echo "$USAGE" >&2
    exit 2
}

# The user keychain search list, one path per line.
read_list() { /usr/bin/security list-keychains -d user | sed -e 's/^[[:space:]]*"//' -e 's/"$//'; }

print_list() { # print_list <header>
    local entry
    echo "$1" >&2
    while IFS= read -r entry; do
        if [ -n "$entry" ]; then echo "    $entry" >&2; fi
    done <<< "$(read_list)"
}

in_list() {
    case $'\n'"$(read_list)"$'\n' in
        *$'\n'"$KC"$'\n'*) return 0 ;;
        *) return 1 ;;
    esac
}

# check_list <before file> <after file> <keychain path>: succeeds when the after list keeps every
# before entry in the same relative order and holds the keychain exactly once (D3 step 4).
check_list() {
    local before=$1 after=$2 kc=$3 entry count found i=0
    local a=()
    while IFS= read -r entry; do
        if [ -n "$entry" ]; then a+=("$entry"); fi
    done < "$after"
    count=$(grep -cxF -- "$kc" "$after" || true)
    if [ "$count" -ne 1 ]; then
        err "the keychain search list holds $kc $count times instead of once"
        return 1
    fi
    while IFS= read -r entry; do
        if [ -z "$entry" ]; then continue; fi
        found=0
        while [ "$i" -lt "${#a[@]}" ]; do
            i=$((i + 1))
            if [ "${a[$((i - 1))]}" = "$entry" ]; then
                found=1
                break
            fi
        done
        if [ "$found" -eq 0 ]; then
            if grep -qxF -- "$entry" "$after"; then
                err "the keychain search list entry $entry moved out of its earlier order"
            else
                err "the keychain search list lost the entry $entry"
            fi
            return 1
        fi
    done < "$before"
}

unlock() { /usr/bin/security unlock-keychain -p "$(< "$PW_FILE")" "$KC" 2> /dev/null; }

# The SHA-1 of the single "Halo Local Development" code-signing identity in the keychain.
# Untrusted identities are listed only without -v.
identity_sha1() {
    local out hashes
    out=$(/usr/bin/security find-identity -p codesigning "$KC" 2> /dev/null) || return 1
    hashes=$(printf '%s\n' "$out" | awk -v cn="\"$CN\"" 'index($0, cn) { print $2 }' \
        | grep -E '^[0-9A-F]{40}$' | sort -u || true)
    if [ -z "$hashes" ] || [ "$(printf '%s\n' "$hashes" | wc -l | tr -d ' ')" != 1 ]; then return 1; fi
    printf '%s\n' "$hashes"
}

# Runs a command with its stderr kept back unless it fails.
quiet() { "$@" 2> "$TMP/err" || { cat "$TMP/err" >&2; return 1; }; }

on_exit() {
    local status=$?
    if [ "$CREATING" = 1 ]; then
        err "setup failed; removing what this run created"
        if [ -e "$KC" ]; then /usr/bin/security delete-keychain "$KC" 2> /dev/null || rm -f "$KC"; fi
        rm -f "$PW_FILE"
        if [ "$CREATED_DIR" = 1 ]; then rmdir "$DIR" 2> /dev/null || true; fi
        print_list "keychain search list after:" || true
    fi
    if [ -n "$TMP" ]; then rm -rf "$TMP"; fi
    exit "$status"
}

create_identity() {
    local pw p12pw
    CREATING=1
    if [ ! -d "$DIR" ]; then
        mkdir -p "$DIR"
        CREATED_DIR=1
    fi
    chmod 700 "$DIR"
    pw=$(/usr/bin/openssl rand -hex 32)
    printf '%s' "$pw" > "$PW_FILE"
    chmod 600 "$PW_FILE"

    /usr/bin/security create-keychain -p "$pw" "$KC"
    /usr/bin/security set-keychain-settings "$KC" # no options: never locks on a timeout or on sleep
    /usr/bin/security unlock-keychain -p "$pw" "$KC"

    cat > "$TMP/req.cnf" << EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $CN
[ext]
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
basicConstraints = critical,CA:false
EOF
    quiet /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 -config "$TMP/req.cnf" \
        -keyout "$TMP/key.pem" -out "$TMP/cert.pem"
    p12pw=$(/usr/bin/openssl rand -hex 16)
    HALO_P12_PASSWORD=$p12pw quiet /usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
        -name "$CN" -out "$TMP/id.p12" -passout env:HALO_P12_PASSWORD
    quiet /usr/bin/security import "$TMP/id.p12" -k "$KC" -P "$p12pw" -T /usr/bin/codesign > /dev/null
    quiet /usr/bin/security set-key-partition-list -S apple-tool:,apple: -s -k "$pw" "$KC" > /dev/null
    CREATING=0
}

cmd_install() {
    local before=() entry sha certs
    TMP=$(mktemp -d)
    read_list > "$TMP/before"
    while IFS= read -r entry; do
        if [ -n "$entry" ]; then before+=("$entry"); fi
    done < "$TMP/before"
    print_list "keychain search list before:"
    if [ "${#before[@]}" -eq 0 ]; then die "the keychain search list is empty; refusing to change it"; fi

    if [ -e "$KC" ]; then
        if [ ! -f "$PW_FILE" ]; then
            die "$KC exists but its password file is missing. Run make dev-signing-remove and then make dev-signing; this creates a new certificate and resets Debug TCC grants once."
        fi
        unlock || die "cannot unlock $KC with its password file; run make dev-signing-remove and then make dev-signing"
        sha=$(identity_sha1) || die "$KC holds no single \"$CN\" code-signing identity"
        certs=$(/usr/bin/security find-certificate -a -c "$CN" -Z "$KC" | sed -n 's/^SHA-1 hash: //p')
        if [ "$certs" != "$sha" ]; then die "$KC must hold exactly one \"$CN\" certificate, matching its identity"; fi
    else
        create_identity
        sha=$(identity_sha1) || die "the new keychain $KC holds no \"$CN\" code-signing identity"
    fi

    if ! in_list; then /usr/bin/security list-keychains -d user -s "${before[@]}" "$KC"; fi
    read_list > "$TMP/after"
    print_list "keychain search list after:"
    check_list "$TMP/before" "$TMP/after" "$KC" || die "the keychain search list read back after the update is wrong"
    echo "Halo development identity: $sha ($CN)" >&2
}

cmd_remove() {
    local rest=() entry
    if [ ! -e "$KC" ] && [ ! -e "$DIR" ] && ! in_list; then
        echo "no Halo development identity installed" >&2
        return 0
    fi
    print_list "keychain search list before:"
    if in_list; then
        while IFS= read -r entry; do
            if [ -n "$entry" ] && [ "$entry" != "$KC" ]; then rest+=("$entry"); fi
        done <<< "$(read_list)"
        if [ "${#rest[@]}" -eq 0 ]; then die "removing $KC would leave the keychain search list empty; refusing"; fi
        /usr/bin/security list-keychains -d user -s "${rest[@]}"
        if [ "$(read_list)" != "$(printf '%s\n' "${rest[@]}")" ]; then
            die "the keychain search list read back after the update is wrong"
        fi
    fi
    if [ -e "$KC" ]; then /usr/bin/security delete-keychain "$KC" 2> /dev/null || rm -f "$KC"; fi
    rm -f "$PW_FILE"
    if [ -d "$DIR" ]; then rmdir "$DIR" || die "$DIR holds other files and was left in place"; fi
    print_list "keychain search list after:"
    echo "Debug TCC grants for io.github.camkeith.halo.dev no longer match any build. Optional cleanup: tccutil reset All io.github.camkeith.halo.dev" >&2
}

cmd_identity() {
    local fix="run make dev-signing to repair it" sha
    if [ "$1" != Debug ] || [ ! -e "$KC" ]; then return 0; fi
    if [ ! -f "$PW_FILE" ]; then die "the Halo development keychain has no password file; $fix"; fi
    unlock || die "cannot unlock the Halo development keychain $KC; $fix"
    in_list || die "the Halo development keychain $KC is not in the keychain search list; $fix"
    sha=$(identity_sha1) || die "no \"$CN\" identity in $KC; $fix"
    echo "$sha"
}

trap on_exit EXIT
case "${1:-}" in
    install) if [ $# -eq 1 ]; then cmd_install; else usage; fi ;;
    remove) if [ $# -eq 1 ]; then cmd_remove; else usage; fi ;;
    identity) if [ $# -eq 2 ]; then cmd_identity "$2"; else usage; fi ;;
    check-list) if [ $# -eq 4 ]; then check_list "$2" "$3" "$4"; else usage; fi ;;
    *) usage ;;
esac
