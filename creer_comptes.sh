#!/bin/bash
# Import des étudiants et préparation des répertoires de promotion.
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C
umask 077

journal=/var/log/creer_comptes.log
secrets=/root/identifiants_etudiants.csv
base=/srv/groupes
simulation=0
crees=0
ignores=0
erreurs=0
declare -A comptes=() groupes=()

usage() {
    printf 'Usage : %s [-n] etudiants.csv | %s -h\n' "$0" "$0"
}

aide() {
    usage
    cat <<'FIN'
Importer un CSV UTF-8 avec en-tête login;nom;prenom;groupe.
  -n  Simuler en tant que root, sans créer de fichiers ni de comptes.
  -h  Afficher cette aide sans privilèges.
Login : 3 à 16 caractères parmi a-z et 0-9.
Groupe : nom Linux simple, hors groupes système.
Les comptes existants restent inchangés. Les nouveaux comptes ont un
mot de passe temporaire à renouveler dès la première connexion.
Journal : /var/log/creer_comptes.log
Identifiants : /root/identifiants_etudiants.csv (root, 600).
Codes : 0 succès, 1 privilèges, 2 usage ou en-tête, 3 incident.
FIN
}

fatal() {
    printf 'Erreur : %s\n' "$1" >&2
    exit 3
}

log() {
    local ligne
    printf -v ligne '%(%F %T %z)T | %s' -1 "$*"
    printf '%s\n' "$ligne"
    if (( ! simulation )); then
        printf '%s\n' "$ligne" >> "$journal" || fatal "journal inaccessible"
    fi
}

# Refuser un lien et ne jamais tronquer les résultats d'un import précédent.
proteger() {
    local f=$1
    [[ ! -L $f && ( ! -e $f || -f $f ) ]] || fatal "chemin non sûr : $f"
    if ! touch -- "$f" || ! chown root:root "$f" || ! chmod 600 "$f"; then
        fatal "protection de $f"
    fi
}

while getopts ':nh' opt; do
    case $opt in
        n) simulation=1 ;;
        h) aide; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done
shift "$((OPTIND - 1))"
if (( EUID != 0 )); then
    printf 'Erreur : exécution réservée à root.\n' >&2
    exit 1
fi
if (( $# != 1 )) || [[ ! -f $1 || ! -r $1 ]]; then
    usage >&2
    exit 2
fi
# Descripteur séparé pour que les commandes ne consomment pas le CSV.
exec 3< "$1" || exit 2
entete=''
IFS= read -r entete <&3 || [[ -n $entete ]] || { usage >&2; exit 2; }
entete=${entete#$'\xef\xbb\xbf'}
if [[ ${entete%$'\r'} != 'login;nom;prenom;groupe' ]]; then
    printf 'En-tête attendu : login;nom;prenom;groupe\n' >&2
    usage >&2
    exit 2
fi

if (( simulation )); then
    log 'SIMULATION | aucune écriture'
else
    # Le verrou évite deux imports simultanés sur la même machine.
    exec 9> /run/creer_comptes.lock
    flock -n 9 || fatal "import déjà en cours"
    proteger "$journal"
    log "Début de l'import"
    for outil in getent groupadd useradd usermod chpasswd chage openssl setfacl; do
        command -v "$outil" >/dev/null || { log "ERREUR | $outil absent"; exit 3; }
    done
    proteger "$secrets"
    if [[ ! -s $secrets ]]; then
        printf 'login;mot_de_passe\n' >> "$secrets"
    fi
    [[ ! -L $base ]] || fatal "lien interdit : $base"
    install -d -o root -g root -m 0755 "$base"
fi

preparer_groupe() {
    local g=$1 dossier="$base/$1" fiche gid rc
    [[ ! -L $dossier ]] || return 1
    if fiche=$(getent group "$g"); then
        IFS=: read -r _ _ gid _ <<< "$fiche"
        # Éviter notamment les groupes root, sudo et adm.
        [[ $gid =~ ^[0-9]+$ ]] || return 1
        (( gid >= 1000 && gid != 65534 )) || return 1
    else
        rc=$?
        (( rc == 2 )) || return 1
        log "Création du groupe $g"
        if (( ! simulation )); then
            groupadd "$g" || return 1
        fi
    fi
    log "Partage $dossier | SGID 2770 et ACL par défaut"
    if (( ! simulation )); then
        mkdir -p -- "$dossier" || return 1
        chown "root:$g" "$dossier" || return 1
        # Réinitialiser les ACL du dossier dédié, sans toucher à son contenu.
        setfacl -b -k "$dossier" || return 1
        chmod 2770 "$dossier" || return 1
        setfacl -d -m u::rwx,g::rwx,o::--- "$dossier" || return 1
    fi
    groupes[$g]=1
}

creer() {
    local u=$1 nom=$2 prenom=$3 g=$4 mdp
    local home="/home/$u"
    [[ ! -e $home && ! -L $home ]] || { log "Dossier déjà présent : $home"; return 1; }
    log "Création de $u | $g | $home (700) | /bin/bash"
    if (( ! simulation )); then
        mdp=$(openssl rand -base64 18) || return 1
        [[ -n $mdp ]] || return 1
        # useradd crée d'abord un compte verrouillé. Aucun secret en argument.
        useradd -m -d "$home" -s /bin/bash -c "$prenom $nom" -g "$g" "$u" || return 1
        chmod 700 "$home" || return 1
        printf '%s:%s\n' "$u" "$mdp" | chpasswd || return 1
        if ! chage -d 0 "$u" || ! printf '%s;%s\n' "$u" "$mdp" >> "$secrets"; then
            usermod -L "$u" || log "ALERTE | vérifier immédiatement le verrouillage de $u"
            return 1
        fi
    fi
    log "$u | mot de passe temporaire, changement obligatoire"
    comptes[$u]=1
}

echec() {
    erreurs=$((erreurs + 1))
    log "ERREUR ligne $numero | $1"
}

numero=1
while IFS= read -r ligne <&3 || [[ -n $ligne ]]; do
    numero=$((numero + 1))
    ligne=${ligne%$'\r'}
    [[ $ligne =~ ^[[:space:]]*$ ]] && continue
    # Exactement trois séparateurs, noms non vides et sans séparateur passwd.
    separateurs=${ligne//[!;]/}
    IFS=';' read -r login nom prenom groupe <<< "$ligne"
    if [[ $separateurs != ';;;' || ! $login =~ ^[a-z0-9]{3,16}$ ||
          ! $groupe =~ ^[a-z_][a-z0-9_-]{0,31}$ ||
          ! $nom =~ [^[:space:]] || ! $prenom =~ [^[:space:]] ||
          $nom$prenom =~ [,:[:cntrl:]] ]]; then
        echec "format CSV, login, nom ou groupe invalide"
        continue
    fi
    if [[ ! ${groupes[$groupe]+ok} ]] && ! preparer_groupe "$groupe"; then
        echec "groupe ou partage refusé : $groupe"
        continue
    fi
    # getent passwd interprète un argument numérique comme UID.
    if [[ $login =~ ^[0-9]+$ ]]; then
        existe=$(getent passwd | awk -F: -v u="$login" '("x"$1)==("x"u){print "oui"}')
    elif existe=$(getent passwd "$login"); then
        existe=oui
    else
        rc=$?
        if (( rc != 2 )); then
            echec "consultation impossible pour $login"
            continue
        fi
        existe=''
    fi
    if [[ -n $existe || ${comptes[$login]+ok} ]]; then
        ignores=$((ignores + 1))
        log "Ignoré : $login existe déjà"
    elif creer "$login" "$nom" "$prenom" "$groupe"; then
        crees=$((crees + 1))
    else
        echec "création incomplète de $login, vérifier le compte et son dossier"
    fi
done
exec 3<&-
log "Bilan | créés=$crees ignorés=$ignores erreurs=$erreurs"
if (( erreurs > 0 )); then exit 3; fi
