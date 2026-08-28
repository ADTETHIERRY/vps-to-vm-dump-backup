# backup-dumps

Système de sauvegarde automatisée de dumps (du lundi au vendredi) avec relay local et rotation sur VM VMware.

---

## Architecture

```
[VPS Cloud]                [Machine Locale]              [VM VMware]
    |                           |                             |
    |   SCP via VPN OpenVPN     |    SCP réseau local         |
    |  (VPS_SSH_KEY)            |   (VM_SSH_KEY)              |
    |-------------------------->|--------------------------->  |
    |                           |                             |
  dump.sql               staging/ (1 fichier)         dumps/ (max 7)
                          YYYY-MM-DD_dump.sql          avec rotation
```

**Flux en 3 étapes :**
1. Téléchargement du dump depuis le **VPS** via le tunnel **VPN OpenVPN**
2. Nettoyage du staging local (1 seul fichier conservé) puis copie vers la **VM VMware** via réseau local
3. **Rotation** sur la VM : conservation de `MAX_DUMPS` fichiers maximum (suppression du plus ancien)

---

## Structure du projet

```
backup-dumps/
├── data_env          ← À remplir avec vos paramètres
├── backup_dump.sh    ← Script principal
├── backup.log        ← Journal d'exécution du script (créé automatiquement)
├── cron.log          ← Sortie brute des exécutions cron (créé automatiquement)
└── README.md         ← Ce fichier
```

---

## 1. Prérequis

- **VPN OpenVPN actif** sur la machine locale avant toute exécution
- Accès SSH configuré vers le VPS (clé SSH autorisée dans `~/.ssh/authorized_keys` du VPS)
- Accès SSH configuré vers la VM VMware (clé SSH autorisée dans `~/.ssh/authorized_keys` de la VM)
- Commandes `scp` et `ssh` disponibles sur la machine locale

---

## 2. Remplir `data_env`

| Variable | Description | Exemple |
|---|---|---|
| `VPS_USER` | Utilisateur SSH du VPS | `ubuntu` |
| `VPS_HOST` | IP du VPS via VPN | `10.8.0.1` |
| `VPS_SSH_KEY` | Clé SSH privée pour le VPS | `/home/user/.ssh/id_rsa_vps` |
| `VPS_DUMP_PATH` | Chemin absolu du dump sur le VPS | `/var/backups/mydb.sql` |
| `LOCAL_STAGING_DIR` | Répertoire staging local (1 fichier) | `/home/user/dumps_staging` |
| `VM_USER` | Utilisateur SSH de la VM VMware | `vmadmin` |
| `VM_HOST` | IP de la VM sur le réseau local | `192.168.1.50` |
| `VM_SSH_KEY` | Clé SSH privée pour la VM | `/home/user/.ssh/id_rsa_vm` |
| `VM_DUMP_DIR` | Répertoire des dumps sur la VM | `/home/vmadmin/dumps` |
| `MAX_DUMPS` | Nombre max de dumps sur la VM | `7` |

---

## 3. Rendre le script exécutable

```bash
chmod +x /chemin/vers/backup-dumps/backup_dump.sh
```

---

## 4. Tester manuellement

S'assurer que le VPN est actif, puis :

```bash
/chemin/vers/backup-dumps/backup_dump.sh
```

Vérifier le journal :

```bash
cat /chemin/vers/backup-dumps/backup.log
```

---

## 5. Planifier avec cron (du lundi au vendredi à 10h30)

```bash
crontab -e
```

Ajouter à la fin :

```
30 10 * * 1-5 /chemin/vers/backup-dumps/backup_dump.sh >> /chemin/vers/backup-dumps/cron.log 2>&1
```

> ⚠️ Remplacer `/chemin/vers/backup-dumps/` par le chemin absolu réel.

> ℹ️ La sortie de cron est redirigée vers `cron.log`, **pas** vers `backup.log` : le script écrit déjà
> lui-même dans `backup.log` (via `tee`), rediriger cron au même endroit dupliquerait chaque ligne.
> `cron.log` ne recueille donc que ce qui échappe à la fonction `log()` (erreurs brutes de `scp`/`ssh`).

Vérifier l'enregistrement :

```bash
crontab -l
```

---

## 6. Nommage des fichiers

Le dump est renommé avec la date du **jour précédent** lors de la copie :

```
YYYY-MM-DD_nom_original.sql
```

**Exemple** : cron exécuté le vendredi `2026-08-28`, dump distant `mydb.sql` → fichier VM : `2026-08-27_mydb.sql`

> ⚠️ Le script ne tournant pas le week-end, l'exécution du **lundi** récupère le dump daté du **dimanche**
> (jour précédent) ; les dumps du vendredi et du samedi ne sont jamais rapatriés.

---

## 7. Comportement de la rotation

| Exécution | Action | Dumps sur la VM après |
|---|---|---|
| J1 | Copie dump J0 | `J0` |
| J2 | Copie dump J1 | `J0, J1` |
| ... | ... | ... |
| J7 | Copie dump J6 | `J0, J1, J2, J3, J4, J5, J6` |
| J8 | Copie dump J7 → supprime J0 | `J1, J2, J3, J4, J5, J6, J7` |

`J1`…`J8` désignent les **exécutions** du script, pas les jours calendaires : à raison de 5 exécutions
par semaine, les 7 dumps conservés couvrent environ une semaine et demie.

---

## 8. Lecture du journal

Le fichier `backup.log` trace toutes les opérations :

```
[2026-08-28 10:30:01] DÉMARRAGE DE LA SAUVEGARDE
[2026-08-28 10:30:01] ÉTAPE 1 : Téléchargement depuis le VPS
[2026-08-28 10:30:05] SUCCÈS : Dump téléchargé → 2026-08-27_mydb.sql (12M)
[2026-08-28 10:30:05] ÉTAPE 2 : Copie vers la VM VMware
[2026-08-28 10:30:08] SUCCÈS : Dump copié sur la VM
[2026-08-28 10:30:08] ÉTAPE 3 : Rotation des dumps sur la VM (max 7)
[2026-08-28 10:30:09] Aucune rotation nécessaire.
[2026-08-28 10:30:09] SAUVEGARDE TERMINÉE AVEC SUCCÈS
```
