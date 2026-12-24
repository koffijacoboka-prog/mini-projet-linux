#!/bin/bash
# Sauvegarde complète, vérifiée avant publication, avec sept versions.
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C
umask 077
destination=/var/backups/etudiants
journal=/var/log/sauvegarde_homes.log
temporaire=''

if (( EUID != 0 )); then
    printf 'Erreur : exécution réservée à root.\n' >&2
    exit 1
fi

log() {
    printf '%(%F %T %z)T | %s\n' -1 "$*" >> "$journal"
}

fin() {
    local code=$?
    if [[ -n $temporaire ]]; then rm -f -- "$temporaire"; fi
    if (( code != 0 )); then log "ÉCHEC | code $code"; fi
}

[[ ! -L $journal && ( ! -e $journal || -f $journal ) ]] || exit 1
touch "$journal"
chown root:root "$journal"
chmod 600 "$journal"
trap fin EXIT
trap 'exit 130' INT TERM HUP
log 'Début de la sauvegarde'
exec 2>> "$journal"
exec 9> /run/sauvegarde_homes.lock
flock -n 9 || { log 'Autre sauvegarde en cours'; exit 1; }

for source in /home /srv/groupes; do
    if [[ ! -d $source || -L $source ]]; then
        log "Source absente ou non conforme : $source"
        exit 1
    fi
done
[[ ! -L $destination ]] || exit 1
install -d -o root -g root -m 0700 "$destination"
# Même système de fichiers pour un renommage atomique après validation.
temporaire=$(mktemp "$destination/.en_cours.XXXXXXXX")
archive="$destination/etudiants_$(date -u +%Y%m%d_%H%M%S_%N).tar.gz"
tar --acls --xattrs --numeric-owner -czf "$temporaire" -C / home srv/groupes
gzip -t "$temporaire"
tar -tzf "$temporaire" >/dev/null
mv -- "$temporaire" "$archive"
temporaire=''
log "Archive vérifiée : $archive"

# Les horodatages UTC de longueur fixe se trient par ordre chronologique.
shopt -s nullglob
archives=()
for fichier in "$destination"/etudiants_*.tar.gz; do
    if [[ ${fichier##*/} =~ ^etudiants_[0-9]{8}_[0-9]{6}_[0-9]{9}\.tar\.gz$ ]]; then
        archives+=("$fichier")
    fi
done
for ((i=0; i<${#archives[@]}-7; i++)); do
    rm -- "${archives[i]}"
    log "Rotation : suppression de ${archives[i]}"
done
log 'Sauvegarde terminée'
printf 'Sauvegarde vérifiée : %s\n' "$archive"
