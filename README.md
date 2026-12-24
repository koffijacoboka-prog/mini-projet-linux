# Mini-projet Linux • Administration des comptes étudiants

**OKA Koffi Jacob** — Monôme, FST Tanger, LST IDAI S5, 2026–2027  
Module Système Linux • Chapitre 12 • Hassan ZILI

Le script `creer_comptes.sh` importe les comptes et crée les espaces collaboratifs. Le script `sauvegarde_homes.sh` archive les données et garde les sept dernières versions. L’aide `-h` et le contrôle des logins constituent les deux bonus choisis.

## 1. Contenu du dépôt

Le rapport [Rapport_Linux_OKA_Koffi_Jacob.pdf](Rapport_Linux_OKA_Koffi_Jacob.pdf) présente les captures de la session du 24 décembre 2026. Les sorties de la simulation, des deux imports, des cas d’erreur, des contrôles de partage et de ShellCheck figurent dans le dossier `resultats/`.

Les essais ont été réalisés sous Debian avec WSL 2 dans un environnement à montages temporaires. Les commandes ci-dessous permettent de reproduire les contrôles sur une machine Linux de test. Elles modifient les comptes et dossiers de cette machine. La tâche cron est fournie séparément et n’a pas été activée pendant les essais.

## 2. Mode d’emploi sur une VM Linux

Prendre un instantané de la VM avant l’essai. L’import réel modifie les utilisateurs, les groupes et les droits des dossiers dédiés. Employer un CSV de confiance. Les identifiants du jeu d’essai ne doivent pas servir sur une machine de production.

```bash
sudo apt update
sudo apt install bash passwd util-linux openssl acl tar gzip cron shellcheck
chmod +x creer_comptes.sh sauvegarde_homes.sh
./creer_comptes.sh -h
sudo ./creer_comptes.sh -n etudiants.csv
sudo ./creer_comptes.sh etudiants.csv
sudo ./creer_comptes.sh etudiants.csv
sudo ./creer_comptes.sh tests/erreurs.csv
```

Le dernier appel doit renvoyer 3 sur les données d’erreur. Rétablir l’instantané pour nettoyer les comptes d’essai.

### Entrée et contrôles

Le fichier UTF-8 contient une ligne par étudiant au format `login;nom;prenom;groupe`. Les champs ne peuvent pas contenir de point-virgule ou de saut de ligne. Les noms composés avec espaces, accents, traits d’union ou apostrophes sont possibles. L’import accepte le BOM UTF-8, les fins de ligne Windows et la dernière ligne sans retour final.

Le login respecte `^[a-z0-9]{3,16}$`. Le groupe commence par une minuscule ou un soulignement et contient au plus 32 caractères simples. Les groupes système de GID inférieur à 1000 et le GID 65534 sont refusés. Utiliser exclusivement des groupes de promotion dédiés. Le script réapplique les ACL à la racine des partages, sans modifier récursivement leurs fichiers. Le mode simulation ne vérifie pas la disponibilité réelle des ressources au moment de la création.

| Code d’import | Signification |
|---|---|
| 0 | Opération terminée ou aide affichée |
| 1 | Privilèges insuffisants |
| 2 | Option incorrecte, fichier absent, illisible ou en-tête invalide |
| 3 | Au moins une ligne en erreur ou incident signalé pendant l’import |

Un compte existant est ignoré. En cas d’échec après `useradd`, vérifier l’état du compte et du dossier mentionnés dans le journal avant de reprendre. Le script ne supprime jamais un compte pour corriger un incident.

### Traces et confidentialité

- `/var/log/creer_comptes.log` contient les opérations datées et le bilan.
- `/root/identifiants_etudiants.csv` reçoit uniquement les nouveaux identifiants. Propriétaire root et mode 600. Distribuer les mots de passe par un canal individuel sûr puis retirer le fichier. Ne jamais le publier ou en faire une capture.
- `/home/<login>` est privé (700). Le shell est `/bin/bash` et le commentaire contient le prénom suivi du nom.
- `/srv/groupes/<groupe>` appartient à root et au groupe concerné. Le SGID transmet le groupe et l’ACL par défaut autorise l’écriture collaborative pour les fichiers créés normalement. Une application qui exige explicitement un mode privé peut limiter cet héritage.

```bash
getent passwd salaoui
sudo chage -l salaoui
sudo stat -c '%a %U %G %n' /home/salaoui /srv/groupes/gi1 /root/identifiants_etudiants.csv
sudo getfacl /srv/groupes/gi1
sudo tail /var/log/creer_comptes.log
shellcheck creer_comptes.sh sauvegarde_homes.sh
```

## 3. Sauvegarde et programmation

Effectuer le premier import avant la sauvegarde. Le script refuse une source absente et enregistre l’échec. La rotation ne concerne que les archives générées avec le format de nom prévu. Les horodatages des archives sont en UTC.

```bash
sudo ./sauvegarde_homes.sh
sudo ls -lt /var/backups/etudiants/
sudo tail /var/log/sauvegarde_homes.log
sudo install -o root -g root -m 0755 sauvegarde_homes.sh /usr/local/sbin/
sudo install -o root -g root -m 0644 cron/etudiants /etc/cron.d/etudiants
sudo systemctl enable --now cron
```

La ligne système ci-dessous exécute la sauvegarde tous les jours à 2 h, heure locale du serveur.

```cron
0 2 * * * root /usr/local/sbin/sauvegarde_homes.sh
```

Si la programmation se fait avec `sudo crontab -e`, retirer le champ `root` et ne pas installer le fichier `/etc/cron.d/etudiants` en parallèle.

## 4. Résultats observés sous Debian

| Situation | Contrôle |
|---|---|
| Simulation du CSV Windows | 5 créations prévues, 2 lignes ignorées, aucune écriture |
| Premier import | 5 comptes créés, root et le doublon de salaoui ignorés |
| Deuxième import | 0 création et 7 lignes ignorées, secrets inchangés |
| tests/erreurs.csv | 4 erreurs et aucune création |
| Partage gi1 | Deux membres écrivent, le troisième utilisateur est refusé |
| Huit sauvegardes | Seules les versions 2 à 8 restent disponibles |
| Restauration temporaire | Contenu, SGID et ACL du partage récupérés |
| Source manquante | Échec journalisé, liste des archives inchangée |

