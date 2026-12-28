#!/usr/bin/env bash
set -euo pipefail

# HackOS 95 - Install Barnmedia Live A/V Transcoding Server on skserver (Ubuntu)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_DIR="/opt/barnmedia"
SERVICE_PATH="/etc/systemd/system/barnmedia-stream.service"
RUN_USER="${BARNMEDIA_USER:-scott}"
PORT="${BARNMEDIA_PORT:-8095}"

echo "[1/4] Checking ffmpeg / ffprobe..."
if ! command -v ffmpeg >/dev/null 2>&1 || ! command -v ffprobe >/dev/null 2>&1; then
    sudo apt-get update
    sudo apt-get install -y ffmpeg python3
fi

echo "[2/4] Installing barnmedia_server.py to ${INSTALL_DIR}..."
sudo mkdir -p "${INSTALL_DIR}"
sudo cp "${SCRIPT_DIR}/barnmedia_server.py" "${INSTALL_DIR}/barnmedia_server.py"
sudo chmod 755 "${INSTALL_DIR}/barnmedia_server.py"

echo "[3/4] Installing systemd unit ${SERVICE_PATH}..."
sudo tee "${SERVICE_PATH}" >/dev/null <<EOF
[Unit]
Description=HackOS 95 Barnmedia Live A/V Transcoding Server
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${RUN_USER}
ExecStart=/usr/bin/python3 ${INSTALL_DIR}/barnmedia_server.py --bind 0.0.0.0 --port ${PORT}
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl enable --now barnmedia-stream.service

if command -v ufw >/dev/null 2>&1 && sudo ufw status | grep -q "Status: active"; then
    echo "Allowing 192.168.1.0/24 -> tcp/${PORT} in UFW..."
    sudo ufw allow from 192.168.1.0/24 to any port "${PORT}" proto tcp
fi

echo "[4/4] Verifying local health endpoint..."
sleep 1
curl -fsS "http://127.0.0.1:${PORT}/ping"
curl -fsS "http://127.0.0.1:${PORT}/web/ping" || true
curl -fsS "http://127.0.0.1:${PORT}/spotify/ping" || true
echo ""

# Helper hook script for optional librespot Spotify Connect -> HackOS bridge
sudo tee "${INSTALL_DIR}/librespot_event.sh" >/dev/null <<EOF
#!/usr/bin/env bash
EV="\${PLAYER_EVENT:-idle}"
TITLE="\${NAME:-}"
ARTIST="\${ARTISTS:-}"
ALBUM="\${ALBUM:-}"
DUR="\${DURATION_MS:-0}"
DUR_SEC=\$(( DUR / 1000 ))
curl -fsSG "http://127.0.0.1:${PORT}/spotify/event" \
  --data-urlencode "ev=\${EV}" \
  --data-urlencode "title=\${TITLE}" \
  --data-urlencode "artist=\${ARTIST}" \
  --data-urlencode "album=\${ALBUM}" \
  --data-urlencode "dur=\${DUR_SEC}" >/dev/null 2>&1 || true
EOF
sudo chmod 755 "${INSTALL_DIR}/librespot_event.sh"

echo "Optional: for full Chromium modern-web rendering in HackOS Browser [Mod], run:"
echo "  python3 -m pip install playwright pillow && playwright install chromium"
echo "  sudo systemctl restart barnmedia-stream.service"
echo "Optional: for Spotify 95 full-track streaming, install yt-dlp:"
echo "  python3 -m pip install -U yt-dlp"
echo "Optional: for live Spotify Connect (Premium), run librespot with:"
echo "  mkfifo /tmp/hackos_librespot.pcm"
echo "  librespot --name 'HackOS X41' --backend pipe --device /tmp/hackos_librespot.pcm --onevent ${INSTALL_DIR}/librespot_event.sh"
echo "Optional: link your Spotify Web API playlists at http://<skserver-ip>:${PORT}/spotify/auth"
echo "Installed OK! On HackOS Terminal run: barn host <skserver-ip>:${PORT}"
