#!/bin/bash

# --- KONFIGURATION ---
# IHR USERNAME (bereits eingetragen)
DOCKER_USER="poolhub"

# Die OXZD Version
VERSION="0.7.5"

# Liste der Binaries
BINARIES=(
    "oxzd-x86-64"
    "oxzd-x86-64-c"
    "oxzd-znver2"
    "oxzd-znver2-c"
    "oxzd-znver4"
    "oxzd-znver4-c"
)

# Basis URL für den Download
BASE_URL="https://github.com/Qubic-Solutions/OXZD/releases/download/${VERSION}"

# --- START DES PROCESSES ---

echo "Starte Build-Prozess für OXZD Version ${VERSION}..."

for BIN in "${BINARIES[@]}"
do
    echo "----------------------------------------------------"
    echo "Verarbeite: $BIN"
    
    # Temporäres Verzeichnis erstellen
    mkdir -p temp_build
    cd temp_build

    # Dockerfile erstellen
    # FIX: Der RUN Befehl ist jetzt in EINER Zeile, um Syntaxfehler zu vermeiden.
    cat <<EOF > Dockerfile
FROM nvidia/cuda:12.2.0-base-ubuntu22.04

# Notwendige Tools installieren (wget, ca-certificates)
RUN apt-get update && apt-get install -y wget ca-certificates && rm -rf /var/lib/apt/lists/*

WORKDIR /app

# Den spezifischen Miner herunterladen
RUN wget ${BASE_URL}/${BIN} -O /app/oxzd

# Ausführbar machen
RUN chmod +x /app/oxzd

# Entrypoint setzen
ENTRYPOINT ["/app/oxzd"]
EOF

    # Tag Name generieren
    IMAGE_TAG="${DOCKER_USER}/oxzd:${VERSION}-${BIN}"

    echo "Baue Image: $IMAGE_TAG"
    docker build -t $IMAGE_TAG .

    if [ $? -eq 0 ]; then
        echo "Push zu Docker Hub: $IMAGE_TAG"
        docker push $IMAGE_TAG
    else
        echo "FEHLER beim Bauen von $BIN"
    fi

    # Aufräumen
    cd ..
    rm -rf temp_build

done

echo "----------------------------------------------------"
echo "Fertig! Alle Images wurden erstellt und hochgeladen."
