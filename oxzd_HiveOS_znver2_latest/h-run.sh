#!/bin/bash

# Pfade
LOGFILE="/var/log/miner/custom/custom.log"
> "$LOGFILE" # Log vor dem Start leeren
MINER_DIR=$(dirname "$(readlink -f "$0")")
CONFIG_FILE="$MINER_DIR/oxzd_config.json"
OXZD_CONF="$MINER_DIR/oxzd.conf"

# Prüfe, ob oxzd.conf existiert
if [[ ! -f "$OXZD_CONF" ]]; then
    echo "[OXZD] ERROR: oxzd.conf nicht gefunden!"
    exit 1
fi

# Prüfe, ob die Konfiguration ein gültiges JSON-Format hat
jq . "$OXZD_CONF" >/dev/null 2>&1
if [[ $? -ne 0 ]]; then
    echo "[OXZD] ERROR: Konfigurationsdatei $OXZD_CONF ist kein gültiges JSON!"
    echo "[OXZD] Inhalt der oxzd.conf:"
    cat "$OXZD_CONF"
    exit 1
fi

# ------------------------------------------------------------------
# Liest "idle-command" (mit Bindestrich) aus HiveOS
# Hinweis: CPU-Algos (neptune-cpu, xelis, randomx) und tari_sha3x
# wurden in OXZD 0.8.0 entfernt. Nur GPU-Algos (neptune, xnt) werden
# noch unterstützt. idle-command akzeptiert nur externe Miner-Befehle.
# ------------------------------------------------------------------
GPU_IDLE_COMMAND=$(jq -r '."idle-command" // .gpu_idle_command // ""' "$OXZD_CONF")

MAIN_ALGO_GPU=$(jq -r '.main_algo_gpu // ""' "$OXZD_CONF")

# Adressen lesen
NPT_ADDRESS=$(jq -r '.npt_address // ""' "$OXZD_CONF")
XNT_ADDRESS=$(jq -r '.xnt_address // ""' "$OXZD_CONF")

# Pools lesen
POOL_NEPTUNE=$(jq -r '.npt_url // "stratum+ssl://eu.poolhub.io:4444"' "$OXZD_CONF")
POOL_XNT=$(jq -r '.xnt_url // "stratum+ssl://eu.poolhub.io:30111"' "$OXZD_CONF")

# Worker Name
WORKER_NAME=$(jq -r '.worker_name // ""' "$OXZD_CONF")
if [[ -z "$WORKER_NAME" ]]; then
    WORKER_NAME=$(hostname)
fi

# Prüfe, ob mindestens ein GPU-Algorithmus ausgewählt ist
# Hinweis: CPU-Algos (neptune-cpu, xelis, randomx) und tari_sha3x wurden in OXZD 0.8.0 entfernt
if [[ -z "$MAIN_ALGO_GPU" ]]; then
    echo "[OXZD] ERROR: main_algo_gpu muss gesetzt sein (neptune oder xnt)!"
    exit 1
fi

# Prüfe, ob Adressen gesetzt sind
if [[ -z "$NPT_ADDRESS" && "$MAIN_ALGO_GPU" == "neptune" ]]; then
    echo "[OXZD] ERROR: npt_address muss gesetzt sein für Neptune!"
    exit 1
fi
if [[ -z "$XNT_ADDRESS" && "$MAIN_ALGO_GPU" == "xnt" ]]; then
    echo "[OXZD] ERROR: xnt_address muss gesetzt sein für Nexaint (XNT)!"
    exit 1
fi

# Funktion zum Erstellen der oxzd_config.json
create_config() {
    local selected_algo="$1"
    local algo_list=()

    # Bestimme den Idle-Algorithmus
    local idle_algo_id=""
    
    # Add main algorithm first
    case "$selected_algo" in
        "neptune-gpu")
            algo_list+=("{\"id\": \"neptune-gpu\", \"algo\": \"neptune\", \"pool\": \"$POOL_NEPTUNE\", \"worker_name\": \"$WORKER_NAME\", \"address\": \"$NPT_ADDRESS\", \"password\": \"x\", \"config\": {\"type\": \"gpu\", \"option\": \"all\"}}")
            ;;
        "xnt-gpu")
            algo_list+=("{\"id\": \"xnt-gpu\", \"algo\": \"xnt\", \"pool\": \"$POOL_XNT\", \"worker_name\": \"$WORKER_NAME\", \"address\": \"$XNT_ADDRESS\", \"password\": \"x\", \"config\": {\"type\": \"gpu\", \"option\": \"all\"}}")
            ;;
    esac

    # Idle-Befehl hinzufügen (nur externe Miner-Befehle, z.B. lolminer, trex)
    # OXZD 0.8.0 hat tari_sha3x, xelis_v2, randomx und neptune-CPU entfernt.
    # Das "oxzd/idle command overlapping"-Problem (VRAM-OOM) wurde in 0.8.0 behoben.
    # Das "deadlock on idle switch"-Problem wurde in 0.8.1 behoben.
    if [[ "$GPU_IDLE_COMMAND" == "tari" || "$GPU_IDLE_COMMAND" == "qubic" || "$GPU_IDLE_COMMAND" == "qubic_solo" ]]; then
        echo "[OXZD] ERROR: idle-command '$GPU_IDLE_COMMAND' wird nicht mehr unterstützt (entfernt in OXZD 0.8.0)."
        echo "[OXZD] Bitte einen externen Miner-Befehl verwenden (z.B. './lolminer --algo ...')."
        exit 1
    elif [[ -n "$GPU_IDLE_COMMAND" ]]; then
        # Externer Miner-Befehl (z.B. lolminer, trex, etc.)
        idle_algo_id="my-idle-command"
        CLEAN_IDLE_COMMAND=$(echo "$GPU_IDLE_COMMAND" | sed 's/"/\\"/g')
        algo_list+=("{\"id\": \"my-idle-command\", \"command\": \"$CLEAN_IDLE_COMMAND\"}")
    fi

    # Update idle_algos in the main algorithm entry ONLY if idle_algo_id is set
    if [[ -n "$idle_algo_id" ]]; then
        for i in "${!algo_list[@]}"; do
            # Nur dem Haupt-Algo das idle_algos Feld hinzufügen
            if [[ "${algo_list[$i]}" == *"$selected_algo"* ]]; then
                 algo_list[$i]=$(echo "${algo_list[$i]}" | jq --arg idle_algo_id "$idle_algo_id" '.idle_algos = [$idle_algo_id]')
            fi
        done
    fi

    SELECTED_JSON=$(printf '%s\n' "$selected_algo" | jq -R . | jq -s .)
    ALGO_LIST_JSON=$(printf '%s\n' "${algo_list[@]}" | jq -s .)

    if [[ -z "$SELECTED_JSON" || "$SELECTED_JSON" == "[]" ]]; then
        echo "[OXZD] ERROR: Keine Algorithmen ausgewählt!"
        exit 1
    fi

    jq -n --argjson selected "$SELECTED_JSON" --argjson algo_list "$ALGO_LIST_JSON" \
      '{"selected": $selected, "algo_list": $algo_list}' > "$CONFIG_FILE"

    if [[ ! -s "$CONFIG_FILE" ]]; then
        echo "[OXZD] ERROR: oxzd_config.json konnte nicht erstellt werden!"
        cat "$CONFIG_FILE"
        exit 1
    fi
    echo "[OXZD] Config file $CONFIG_FILE generated successfully."
}

# Bestimme den Hauptalgorithmus
# Hinweis: CPU-Algos (neptune-cpu, xelis, randomx) und tari_sha3x wurden in OXZD 0.8.0 entfernt
SELECTED_ALGO=""
if [[ "$MAIN_ALGO_GPU" == "neptune" ]]; then
    SELECTED_ALGO="neptune-gpu"
elif [[ "$MAIN_ALGO_GPU" == "xnt" ]]; then
    SELECTED_ALGO="xnt-gpu"
fi

if [[ -z "$SELECTED_ALGO" ]]; then
    echo "[OXZD] ERROR: Kein gültiger GPU-Algorithmus ausgewählt! MAIN_ALGO_GPU=$MAIN_ALGO_GPU (gültige Werte: neptune, xnt)"
    exit 1
fi

# Erstelle die anfängliche Konfiguration
create_config "$SELECTED_ALGO"

# Debug: Print generated config
echo "[OXZD] Generated oxzd_config.json:"
cat "$CONFIG_FILE"

# Starte Miner
cd "$MINER_DIR" || { echo "[OXZD] ERROR: Kann Verzeichnis $MINER_DIR nicht öffnen"; exit 1; }
chmod +x oxzd

echo "[OXZD] Starte Miner mit Algorithmus: $SELECTED_ALGO"
case "$SELECTED_ALGO" in
    "neptune-gpu")
        ./oxzd run --algos neptune-gpu 2>&1 | tee -a "$LOGFILE"
        ;;
    "xnt-gpu")
        ./oxzd run --algos xnt-gpu 2>&1 | tee -a "$LOGFILE"
        ;;
    *)
        echo "[OXZD] WARN: Unbekannter Algorithmus: $SELECTED_ALGO"
        exit 1
        ;;
esac