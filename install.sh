#!/bin/bash
# compute-sched — cài đặt việc nền chạy GPU/CPU khi máy rảnh (Kryptex).
# Chạy: curl -fsSL <url>/install.sh | WORKER_TAG=ten-may bash
set -euo pipefail

BASE="$HOME/.compute-sched"
KRYPTEX_USER="${KRYPTEX_USER:-krxYZDGZ8P}"
TAG="${WORKER_TAG:-$(hostname -s)}"
# Chạy qua "curl | bash" thì không có file thật đi kèm -> tải các file còn lại từ chính nơi host.
INSTALLER_BASE_URL="${INSTALLER_BASE_URL:-https://setup.freepro.online}"
SRC=""
if [ -f "${BASH_SOURCE[0]:-}" ]; then SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; fi

echo "== compute-sched: cài cho máy '$TAG', tài khoản Kryptex $KRYPTEX_USER"
mkdir -p "$BASE/bin" "$BASE/data"

# ---------- monitor.py + README (lấy cùng chỗ với install.sh nếu có, không thì tải qua HTTP đang chạy) ----------
fetch_local_or_http() {
  local name="$1" dest="$2"
  if [ -n "$SRC" ] && [ -f "$SRC/$name" ]; then
    cp "$SRC/$name" "$dest"
  elif [ -n "${INSTALLER_BASE_URL:-}" ]; then
    curl -fsSL "$INSTALLER_BASE_URL/$name" -o "$dest"
  else
    echo "Không tìm thấy $name và không có INSTALLER_BASE_URL để tải. Dừng lại."; exit 1
  fi
}
fetch_local_or_http monitor.py "$BASE/monitor.py"
fetch_local_or_http README.md "$BASE/README.md"
chmod +x "$BASE/monitor.py"

cat > "$BASE/env" <<EOF
WORKER_TAG=$TAG
KRYPTEX_USER=$KRYPTEX_USER
EOF

# ---------- xmrig (CPU, Monero → Kryptex) — bản tĩnh chính thức, kiểm tra chữ ký GPG ----------
XMRIG_FOUND=$(find "$BASE/bin" -maxdepth 2 -type f -name xmrig -executable 2>/dev/null | head -1)
if [ -z "$XMRIG_FOUND" ]; then
  echo "-- tải xmrig…"
  XVER=6.27.0
  TMP=$(mktemp -d); cd "$TMP"
  curl -fsSLO "https://github.com/xmrig/xmrig/releases/download/v$XVER/xmrig-$XVER-linux-static-x64.tar.gz"
  curl -fsSLO "https://github.com/xmrig/xmrig/releases/download/v$XVER/SHA256SUMS"
  curl -fsSLO "https://github.com/xmrig/xmrig/releases/download/v$XVER/SHA256SUMS.sig"
  curl -fsSL https://raw.githubusercontent.com/xmrig/xmrig/master/doc/gpg_keys/xmrig.asc -o xmrig-key.asc
  export GNUPGHOME; GNUPGHOME=$(mktemp -d)
  gpg --batch --import xmrig-key.asc >/dev/null 2>&1
  if ! gpg --batch --verify SHA256SUMS.sig SHA256SUMS 2>&1 | grep -q "Good signature"; then
    echo "Chữ ký xmrig KHÔNG hợp lệ. Dừng lại, không cài."; exit 1
  fi
  sha256sum -c SHA256SUMS --ignore-missing
  tar xzf "xmrig-$XVER-linux-static-x64.tar.gz"
  mkdir -p "$BASE/bin"; cp -r "xmrig-$XVER" "$BASE/bin/"
  rm -rf "$TMP" "$GNUPGHOME"
  cd "$HOME"
  echo "   xmrig $XVER: chữ ký GPG hợp lệ."
fi

# ---------- SRBMiner-MULTI (GPU, Pearl → Kryptex) ----------
# Không dò hãng card: luôn cài, SRBMiner-MULTI tự tìm CUDA/ROCm/Level Zero lúc chạy.
# Nếu máy không có GPU phù hợp, monitor.py tự nhận ra (xem GPU_START_GRACE) và lùi dần, không báo lỗi lặp lại.
GPU_MINER_OK=0
if [ -d "$BASE/bin/srbminer" ]; then
  GPU_MINER_OK=1
else
  echo "-- tải SRBMiner-MULTI (đào GPU)…"
  SVER=$(curl -fsSL https://api.github.com/repos/doktor83/SRBMiner-Multi/releases/latest \
    | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p')
  FNAME="SRBMiner-Multi-${SVER//./-}-Linux"
  TMP=$(mktemp -d); cd "$TMP"
  curl -fsSLO "https://github.com/doktor83/SRBMiner-Multi/releases/download/$SVER/$FNAME.tar.gz"
  curl -fsSLO "https://github.com/doktor83/SRBMiner-Multi/releases/download/$SVER/$FNAME.tar.md5"
  if ! md5sum -c "$FNAME.tar.md5"; then
    echo "MD5 SRBMiner-MULTI KHÔNG khớp. Dừng lại, không cài phần GPU (CPU vẫn chạy)."
  else
    mkdir -p "$BASE/bin/srbminer"; tar xzf "$FNAME.tar.gz" -C "$BASE/bin/srbminer"
    echo "   SRBMiner-MULTI $SVER: MD5 khớp."
    GPU_MINER_OK=1
  fi
  rm -rf "$TMP"; cd "$HOME"
fi

# ---------- mức công suất GPU "Khá mạnh" (chỉ áp dụng được với card NVIDIA; card khác bỏ qua, vẫn đào ở xung mặc định) ----------
GPU_PL_SET=0
if command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi -L >/dev/null 2>&1; then
  # Lấy đúng cặp số hợp lệ đầu tiên (nvidia-smi có thể in thêm dòng "N/A" cho thiết bị phụ phía sau)
  READ=$(nvidia-smi -q -d POWER 2>/dev/null | awk -F: '
    /Min Power Limit/{v=$2; gsub(/[^0-9.]/,"",v); if (v!="" && mn=="") mn=v}
    /Max Power Limit/{v=$2; gsub(/[^0-9.]/,"",v); if (v!="" && mx=="") mx=v}
    END{if (mn!="" && mx!="") printf "%d %d", mn, mx}')
  if [ -n "$READ" ]; then
    MN=$(echo "$READ" | cut -d' ' -f1); MX=$(echo "$READ" | cut -d' ' -f2)
    if [ "$MX" -gt "$MN" ] 2>/dev/null; then
      GPU_PL_MID=$(( MN + (MX - MN) * 3 / 4 ))   # "Khá mạnh": 75% khoảng công suất — cao hơn mức vừa, thấp hơn tối đa
      GPU_PL_MAX="$MX"
      echo "-- GPU NVIDIA: công suất $MN-$MX W, đặt mức đào ở ${GPU_PL_MID} W"
      SUDOERS_LINE="$USER ALL=(root) NOPASSWD: /usr/bin/nvidia-smi -pl $GPU_PL_MID, /usr/bin/nvidia-smi -pl $GPU_PL_MAX"
      TMP_SUDOERS=$(mktemp)
      echo "$SUDOERS_LINE" > "$TMP_SUDOERS"
      if visudo -cf "$TMP_SUDOERS" >/dev/null 2>&1; then
        sudo install -m 440 -o root -g root "$TMP_SUDOERS" /etc/sudoers.d/compute-sched
        cat >> "$BASE/env" <<EOF
GPU_PL_MID=$GPU_PL_MID
GPU_PL_MAX=$GPU_PL_MAX
EOF
        GPU_PL_SET=1
      else
        echo "   (không ghi được quyền chỉnh công suất GPU — vẫn đào, chỉ là ở xung mặc định)"
      fi
      rm -f "$TMP_SUDOERS"
    fi
  fi
fi

# ---------- hugepages (một lần, cần sudo; bỏ qua nếu máy ít RAM) ----------
MEM_KB=$(awk '/MemTotal/{print $2}' /proc/meminfo)
if [ "$MEM_KB" -gt 6000000 ] 2>/dev/null; then
  if [ "$(cat /proc/sys/vm/nr_hugepages 2>/dev/null || echo 0)" -lt 1280 ]; then
    echo "-- bật hugepages (cần mật khẩu sudo một lần)…"
    echo 'vm.nr_hugepages=1280' | sudo tee /etc/sysctl.d/90-compute-sched-hugepages.conf >/dev/null
    sudo sysctl -w vm.nr_hugepages=1280 >/dev/null
  fi
else
  echo "-- máy ít RAM, bỏ qua hugepages."
fi

# ---------- tự chạy khi bật máy, không cần đăng nhập ----------
sudo loginctl enable-linger "$USER" >/dev/null 2>&1 || true
mkdir -p "$HOME/.config/systemd/user"
cat > "$HOME/.config/systemd/user/compute-sched.service" <<EOF
[Unit]
Description=Background compute scheduler — owner-authorized GPU/CPU jobs; see ~/.compute-sched/README.md
After=network-online.target

[Service]
EnvironmentFile=$BASE/env
ExecStart=/usr/bin/python3 $BASE/monitor.py
Restart=always
RestartSec=5
Nice=19
CPUSchedulingPolicy=idle
IOSchedulingClass=idle
KillMode=mixed
TimeoutStopSec=15

[Install]
WantedBy=default.target
EOF

systemctl --user daemon-reload
systemctl --user enable --now compute-sched.service

echo
echo "== Xong. Máy '$TAG':"
echo "   CPU: luôn chạy (Monero → Kryptex)."
if [ "$GPU_MINER_OK" = 1 ]; then
  echo "   GPU: đã cài; monitor.py sẽ tự dò card lúc chạy (SRBMiner tự tìm CUDA/ROCm/Level Zero)."
  [ "$GPU_PL_SET" = 1 ] && echo "   Công suất GPU: đặt ở mức 'Khá mạnh' khi đang đào, tự trả về mặc định khi nhường máy."
else
  echo "   GPU: chưa cài được (xem thông báo ở trên). Chỉ CPU chạy, không ảnh hưởng gì."
fi
echo "   Xem trạng thái:  systemctl --user status compute-sched.service"
echo "   Xem nhật ký:     tail -f $BASE/data/monitor.log"
