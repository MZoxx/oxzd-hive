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
# CPU-only Build (kein CUDA). Unterstützte Algos: neptune (CPU), xelis (CPU)
# Idle: nur externe Miner-Befehle via cpu_idle_command
# OXZD Version: 0.7.5
# ------------------------------------------------------------------
CPU_IDLE_COMMAND=$(jq -r '."cpu-idle-command" // .cpu_idle_command // ""' "$OXZD_CONF")
MAIN_ALGO_CPU=$(jq -r '.main_algo_cpu // ""' "$OXZD_CONF")

# Adressen lesen
NPT_ADDRESS=$(jq -r '.npt_address // ""' "$OXZD_CONF")
XELIS_ADDRESS=$(jq -r '.xelis_address // ""' "$OXZD_CONF")

# Pools lesen
POOL_NEPTUNE=$(jq -r '.npt_url // "stratum+ssl://eu.poolhub.io:4444"' "$OXZD_CONF")
POOL_XELIS=$(jq -r '.xelis_url // "stratum+tcp://xelis.mine.zergpool.com:4444"' "$OXZD_CONF")

# Worker Name
WORKER_NAME=$(jq -r '.worker_name // ""' "$OXZD_CONF")
if [[ -z "$WORKER_NAME" ]]; then
    WORKER_NAME=$(hostname)
fi

# CPU-Threads ermitteln (optional: cpu_threads aus Config, sonst alle)
CUSTOM_THREADS=$(jq -r '.cpu_threads // ""' "$OXZD_CONF")
AVAILABLE_THREADS=$(nproc)
if [[ -n "$CUSTOM_THREADS" && "$CUSTOM_THREADS" =~ ^[0-9]+$ && "$CUSTOM_THREADS" -gt 0 ]]; then
    CPU_THREADS="$CUSTOM_THREADS"
else
    CPU_THREADS="$AVAILABLE_THREADS"
fi

# Prüfe, ob ein CPU-Algorithmus gesetzt ist
if [[ -z "$MAIN_ALGO_CPU" ]]; then
    echo "[OXZD] ERROR: main_algo_cpu muss gesetzt sein (neptune oder xelis)"
    echo "[OXZD] Hinweis: Dies ist ein CPU-only Build ohne CUDA-Unterstützung."
    exit 1
fi

# Prüfe Adressen
if [[ -z "$NPT_ADDRESS" && "$MAIN_ALGO_CPU" == "neptune" ]]; then
    echo "[OXZD] ERROR: npt_address muss gesetzt sein für Neptune!"
    exit 1
fi
if [[ -z "$XELIS_ADDRESS" && "$MAIN_ALGO_CPU" == "xelis" ]]; then
    echo "[OXZD] ERROR: xelis_address muss gesetzt sein für Xelis!"
    exit 1
fi

# Funktion zum Erstellen der oxzd_config.json
create_config() {
    local selected_algo="$1"
    local algo_list=()
    local idle_algo_id=""

    # Haupt-Algo hinzufügen
    case "$selected_algo" in
        "neptune-cpu")
            algo_list+=("{\"id\": \"neptune-cpu\", \"algo\": \"neptune\", \"pool\": \"$POOL_NEPTUNE\", \"worker_name\": \"$WORKER_NAME\", \"address\": \"$NPT_ADDRESS\", \"password\": \"x\", \"config\": {\"type\": \"cpu\", \"threads\": $CPU_THREADS}}")
            ;;
        "xelis-cpu")
            algo_list+=("{\"id\": \"xelis-cpu\", \"algo\": \"xelis_v2\", \"pool\": \"$POOL_XELIS\", \"worker_name\": \"$WORKER_NAME\", \"address\": \"$XELIS_ADDRESS\", \"password\": \"x\", \"config\": {\"type\": \"cpu\", \"threads\": $CPU_THREADS}}")
            ;;
    esac

    # Idle: nur externe Befehle (z.B. xmrig, cpuminer)
    if [[ "$CPU_IDLE_COMMAND" == "qubic" || "$CPU_IDLE_COMMAND" == "qubic_solo" || "$CPU_IDLE_COMMAND" == "tari" ]]; then
        echo "[OXZD] ERROR: cpu_idle_command '$CPU_IDLE_COMMAND' wird nicht unterstützt."
        echo "[OXZD] Bitte einen externen Miner-Befehl verwenden (z.B. './xmrig ...')."
        exit 1
    elif [[ -n "$CPU_IDLE_COMMAND" ]]; then
        idle_algo_id="cpu-idle-command"
        CLEAN_IDLE_COMMAND=$(echo "$CPU_IDLE_COMMAND" | sed 's/"/\\"/g')
        algo_list+=("{\"id\": \"cpu-idle-command\", \"command\": \"$CLEAN_IDLE_COMMAND\"}")
    fi

    # idle_algos beim Haupt-Algo setzen
    if [[ -n "$idle_algo_id" ]]; then
        for i in "${!algo_list[@]}"; do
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

# Bestimme den Algorithmus
SELECTED_ALGO=""
if [[ "$MAIN_ALGO_CPU" == "neptune" ]]; then
    SELECTED_ALGO="neptune-cpu"
elif [[ "$MAIN_ALGO_CPU" == "xelis" ]]; then
    SELECTED_ALGO="xelis-cpu"
fi

if [[ -z "$SELECTED_ALGO" ]]; then
    echo "[OXZD] ERROR: Kein gültiger CPU-Algorithmus! main_algo_cpu=$MAIN_ALGO_CPU (gültige Werte: neptune, xelis)"
    exit 1
fi

# Konfiguration erstellen
create_config "$SELECTED_ALGO"

# Debug: Print generated config
echo "[OXZD] Generated oxzd_config.json:"
cat "$CONFIG_FILE"

# Starte Miner
cd "$MINER_DIR" || { echo "[OXZD] ERROR: Kann Verzeichnis $MINER_DIR nicht öffnen"; exit 1; }
chmod +x oxzd

echo "[OXZD] Starte CPU-Miner: $SELECTED_ALGO (Threads: $CPU_THREADS)"
case "$SELECTED_ALGO" in
    "neptune-cpu")
        ./oxzd run --algos neptune-cpu 2>&1 | tee -a "$LOGFILE"
        ;;
    "xelis-cpu")
        ./oxzd run --algos xelis-cpu 2>&1 | tee -a "$LOGFILE"
        ;;
    *)
        echo "[OXZD] WARN: Unbekannter Algorithmus: $SELECTED_ALGO"
        exit 1
        ;;
esac
