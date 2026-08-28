#!/bin/bash
# ============================================================
#  backup_dump.sh
#
#  Flux :
#    1. Téléchargement du dump depuis le VPS (via VPN OpenVPN)
#       → stockage dans un répertoire de staging local (1 seul fichier)
#    2. Copie du dump depuis le staging vers la VM VMware
#       → renommé avec la date du jour précédent
#    3. Rotation sur la VM : conservation de MAX_DUMPS fichiers max
#
#  Prérequis :
#    - VPN OpenVPN actif et connecté avant l'exécution
#    - Accès SSH configuré vers le VPS et vers la VM
#    - Le fichier data_env rempli dans le même répertoire que ce script
# ============================================================

# --- Localisation du script et chargement de la configuration ---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="$SCRIPT_DIR/data_env"
LOG_FILE="$SCRIPT_DIR/backup.log"

if [[ ! -f "$ENV_FILE" ]]; then
    echo "[ERREUR] Fichier data_env introuvable : $ENV_FILE" >&2
    exit 1
fi

source "$ENV_FILE"

# --- Fonction de journalisation ---
log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

# --- Séparateur de session dans le log ---
log "============================================================"
log "  DÉMARRAGE DE LA SAUVEGARDE"
log "============================================================"

# --- Vérification des variables obligatoires ---
REQUIRED_VARS=(
    VPS_USER VPS_HOST VPS_SSH_KEY VPS_DUMP_PATH
    LOCAL_STAGING_DIR
    VM_USER VM_HOST VM_PASSWORD VM_DUMP_DIR
    MAX_DUMPS
)

for VAR in "${REQUIRED_VARS[@]}"; do
    if [[ -z "${!VAR}" ]]; then
        log "ERREUR : La variable '$VAR' est vide dans data_env. Abandon."
        exit 1
    fi
done

# --- Vérification des clés SSH ---
if [[ ! -f "$VPS_SSH_KEY" ]]; then
    log "ERREUR : Clé SSH VPS introuvable : $VPS_SSH_KEY"
    exit 1
fi


# Vérification que sshpass est installé
if ! command -v sshpass &>/dev/null; then
    log "ERREUR : 'sshpass' n'est pas installé. Installez-le avec : sudo apt install sshpass"
    exit 1
fi

# --- Calcul de la date du jour précédent ---
YESTERDAY=$(date -d "yesterday" '+%Y-%m-%d' 2>/dev/null || date -v-1d '+%Y-%m-%d')
REMOTE_FILENAME=$(basename "$VPS_DUMP_PATH")
DATED_FILENAME="${YESTERDAY}_${REMOTE_FILENAME}"

log "Date du dump    : $YESTERDAY"
log "Nom du fichier  : $DATED_FILENAME"

# ============================================================
#  ÉTAPE 1 — Téléchargement du dump depuis le VPS
# ============================================================
log "------------------------------------------------------------"
log "ÉTAPE 1 : Téléchargement depuis le VPS (${VPS_USER}@${VPS_HOST})"
log "------------------------------------------------------------"

# Création du répertoire de staging si nécessaire
if [[ ! -d "$LOCAL_STAGING_DIR" ]]; then
    mkdir -p "$LOCAL_STAGING_DIR"
    log "Répertoire de staging créé : $LOCAL_STAGING_DIR"
fi

# Nettoyage du staging : suppression de l'ancien dump (on ne garde qu'1 fichier)
EXISTING=$(ls -1 "$LOCAL_STAGING_DIR" 2>/dev/null | wc -l)
if [[ $EXISTING -gt 0 ]]; then
    log "Nettoyage du staging : suppression de $EXISTING fichier(s) existant(s)..."
    rm -f "$LOCAL_STAGING_DIR"/*
    log "Staging nettoyé."
fi

# Chemin local de staging pour ce dump
STAGING_FILEPATH="$LOCAL_STAGING_DIR/$DATED_FILENAME"

# Téléchargement via SCP depuis le VPS
scp -i "$VPS_SSH_KEY" \
    -o StrictHostKeyChecking=no \
    -o ConnectTimeout=30 \
    -o ServerAliveInterval=15 \
    "${VPS_USER}@${VPS_HOST}:${VPS_DUMP_PATH}" \
    "$STAGING_FILEPATH"

SCP_VPS_STATUS=$?

if [[ $SCP_VPS_STATUS -ne 0 ]]; then
    log "ERREUR : Échec du téléchargement depuis le VPS (code $SCP_VPS_STATUS)."
    log "         Vérifiez que le VPN est actif et que le VPS est accessible."
    exit 1
fi

# Vérification que le fichier n'est pas vide
if [[ ! -s "$STAGING_FILEPATH" ]]; then
    log "ERREUR : Le fichier téléchargé est vide : $STAGING_FILEPATH"
    rm -f "$STAGING_FILEPATH"
    exit 1
fi

FILESIZE=$(du -sh "$STAGING_FILEPATH" | cut -f1)
log "SUCCÈS : Dump téléchargé dans le staging → $DATED_FILENAME ($FILESIZE)"

# ============================================================
#  ÉTAPE 2 — Copie du dump vers la VM VMware
# ============================================================
log "------------------------------------------------------------"
log "ÉTAPE 2 : Copie vers la VM VMware (${VM_USER}@${VM_HOST})"
log "------------------------------------------------------------"

# Création du répertoire sur la VM si nécessaire
sshpass -p "$VM_PASSWORD" \
    ssh -o StrictHostKeyChecking=no \
        -o ConnectTimeout=30 \
        "${VM_USER}@${VM_HOST}" \
        "mkdir -p '$VM_DUMP_DIR'"

SSH_MKDIR_STATUS=$?

if [[ $SSH_MKDIR_STATUS -ne 0 ]]; then
    log "ERREUR : Impossible de créer le répertoire sur la VM (code $SSH_MKDIR_STATUS)."
    log "         Vérifiez que la VM est accessible sur le réseau local."
    exit 1
fi

# Copie du dump vers la VM
sshpass -p "$VM_PASSWORD" \
    scp -o StrictHostKeyChecking=no \
        -o ConnectTimeout=30 \
        -o ServerAliveInterval=15 \
        "$STAGING_FILEPATH" \
        "${VM_USER}@${VM_HOST}:${VM_DUMP_DIR}/${DATED_FILENAME}"

SCP_VM_STATUS=$?

if [[ $SCP_VM_STATUS -ne 0 ]]; then
    log "ERREUR : Échec de la copie vers la VM (code $SCP_VM_STATUS)."
    exit 1
fi

log "SUCCÈS : Dump copié sur la VM → ${VM_DUMP_DIR}/${DATED_FILENAME}"

# ============================================================
#  ÉTAPE 3 — Rotation des dumps sur la VM
# ============================================================
log "------------------------------------------------------------"
log "ÉTAPE 3 : Rotation des dumps sur la VM (max $MAX_DUMPS)"
log "------------------------------------------------------------"

# Compter les dumps présents sur la VM
DUMP_COUNT=$(sshpass -p "$VM_PASSWORD" \
    ssh -o StrictHostKeyChecking=no \
        -o ConnectTimeout=30 \
        "${VM_USER}@${VM_HOST}" \
        "ls -1 '$VM_DUMP_DIR' | wc -l")

log "Dumps présents sur la VM : $DUMP_COUNT / $MAX_DUMPS"

if [[ $DUMP_COUNT -gt $MAX_DUMPS ]]; then
    EXCESS=$(( DUMP_COUNT - MAX_DUMPS ))
    log "Rotation : suppression de $EXCESS dump(s) ancien(s)..."

    # Récupérer les noms des fichiers les plus anciens et les supprimer
    sshpass -p "$VM_PASSWORD" \
        ssh -o StrictHostKeyChecking=no \
            -o ConnectTimeout=30 \
            "${VM_USER}@${VM_HOST}" \
            "cd '$VM_DUMP_DIR' && ls -1t | tail -n $EXCESS | xargs -I{} rm -fv '{}'" \
        | while read -r line; do log "  SUPPRIMÉ : $line"; done

    log "Rotation terminée."
else
    log "Aucune rotation nécessaire."
fi

# Afficher la liste finale des dumps sur la VM
log "Dumps conservés sur la VM :"
sshpass -p "$VM_PASSWORD" \
    ssh -o StrictHostKeyChecking=no \
        -o ConnectTimeout=30 \
        "${VM_USER}@${VM_HOST}" \
        "ls -1t '$VM_DUMP_DIR'" \
    | while read -r f; do log "  → $f"; done

log "============================================================"
log "  SAUVEGARDE TERMINÉE AVEC SUCCÈS"
log "============================================================"

exit 0
