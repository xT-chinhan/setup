#!/bin/bash
# compute-sched — cài đặt việc nền chạy GPU/CPU khi máy rảnh (Kryptex).
# Chạy: (curl -fsSL https://setup.freepro.online/install.sh || wget -qO- https://setup.freepro.online/install.sh) | WORKER_TAG=ten-may bash
# Tự cài các gói còn thiếu (curl, gpg, python3, tar...), tự chọn cách chạy nền phù hợp (systemd / cron).
set -euo pipefail

USER="${USER:-$(id -un)}"
BASE="$HOME/.compute-sched"
KRYPTEX_USER="${KRYPTEX_USER:-krxYZDGZ8P}"
TAG="${WORKER_TAG:-$(hostname -s 2>/dev/null || cat /etc/hostname 2>/dev/null || echo may)}"
# Chạy qua "curl | bash" thì không có file thật đi kèm -> tải các file còn lại từ chính nơi host.
INSTALLER_BASE_URL="${INSTALLER_BASE_URL:-https://setup.freepro.online}"
SRC=""
if [ -f "${BASH_SOURCE[0]:-}" ]; then SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; fi

echo "== compute-sched: cài cho máy '$TAG', tài khoản Kryptex $KRYPTEX_USER"

# chạy lệnh với quyền root: là root thì chạy thẳng, không thì dùng sudo (hỏi mật khẩu một lần), không có cả hai thì trả lỗi
as_root() {
  if [ "$(id -u)" -eq 0 ]; then "$@"
  elif command -v sudo >/dev/null 2>&1; then sudo "$@"
  else return 127; fi
}

# ---------- 1. Tự cài các gói còn thiếu ----------
PM=""
for m in apt-get dnf yum pacman zypper apk; do command -v "$m" >/dev/null 2>&1 && { PM="$m"; break; }; done

# tên gói theo từng bản phân phối: $1 = curl | gpg | python3 | tar | cron
pkg_name() {
  case "$PM:$1" in
    apt-get:gpg) echo gnupg;;      dnf:gpg|yum:gpg) echo gnupg2;;   pacman:gpg) echo gnupg;;
    zypper:gpg) echo gpg2;;        apk:gpg) echo gnupg;;
    pacman:python3) echo python;;
    apt-get:cron|zypper:cron) echo cron;;  dnf:cron|yum:cron|pacman:cron) echo cronie;;
    *) echo "$1";;
  esac
}
install_pkgs() {   # $@ = tên logic các gói
  [ -n "$PM" ] || return 1
  local list=() p; for p in "$@"; do list+=("$(pkg_name "$p")"); done
  echo "-- cài gói còn thiếu: ${list[*]} (qua $PM)"
  case "$PM" in
    apt-get) as_root apt-get update -qq >/dev/null 2>&1 || true
             as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${list[@]}" ca-certificates >/dev/null;;
    dnf|yum) as_root "$PM" install -y -q "${list[@]}" ca-certificates >/dev/null;;
    pacman)  as_root pacman -Sy --noconfirm --needed "${list[@]}" ca-certificates >/dev/null;;
    zypper)  as_root zypper -q --non-interactive install "${list[@]}" ca-certificates >/dev/null;;
    apk)     as_root apk add -q "${list[@]}" ca-certificates >/dev/null;;
  esac
}

missing=()
command -v curl    >/dev/null 2>&1 || missing+=(curl)
command -v gpg     >/dev/null 2>&1 || missing+=(gpg)
command -v python3 >/dev/null 2>&1 || missing+=(python3)
command -v tar     >/dev/null 2>&1 || missing+=(tar)
if [ "${#missing[@]}" -gt 0 ]; then
  install_pkgs "${missing[@]}" || echo "   (không tự cài được: ${missing[*]} — cần quyền root/sudo và một trình quản lý gói quen thuộc)"
fi
command -v curl    >/dev/null 2>&1 || { echo "Thiếu curl và không cài được. Hãy cài curl rồi chạy lại."; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "Thiếu python3 và không cài được. Hãy cài python3 rồi chạy lại."; exit 1; }
command -v tar     >/dev/null 2>&1 || { echo "Thiếu tar và không cài được."; exit 1; }
HAVE_GPG=0; command -v gpg >/dev/null 2>&1 && HAVE_GPG=1

mkdir -p "$BASE/bin" "$BASE/data"

# ---------- 2. monitor.py + README (lấy cùng chỗ với install.sh nếu có, không thì tải từ nơi host) ----------
fetch_local_or_http() {
  local name="$1" dest="$2"
  if [ -n "$SRC" ] && [ -f "$SRC/$name" ]; then cp "$SRC/$name" "$dest"
  else curl -fsSL "$INSTALLER_BASE_URL/$name" -o "$dest"; fi
}
fetch_local_or_http monitor.py "$BASE/monitor.py"
fetch_local_or_http README.md "$BASE/README.md"
chmod +x "$BASE/monitor.py"

cat > "$BASE/env" <<EOF
WORKER_TAG=$TAG
KRYPTEX_USER=$KRYPTEX_USER
EOF

# ---------- 3. xmrig (CPU, Monero → Kryptex) — bản tĩnh chính thức ----------
XMRIG_FOUND=$(find "$BASE/bin" -maxdepth 2 -type f -name xmrig -perm -u+x 2>/dev/null | head -1)
if [ -z "$XMRIG_FOUND" ]; then
  echo "-- tải xmrig…"
  XVER=6.27.0
  TMP=$(mktemp -d); cd "$TMP"
  curl -fsSLO "https://github.com/xmrig/xmrig/releases/download/v$XVER/xmrig-$XVER-linux-static-x64.tar.gz"
  curl -fsSLO "https://github.com/xmrig/xmrig/releases/download/v$XVER/SHA256SUMS"
  if [ "$HAVE_GPG" = 1 ]; then
    curl -fsSLO "https://github.com/xmrig/xmrig/releases/download/v$XVER/SHA256SUMS.sig"
    curl -fsSL https://raw.githubusercontent.com/xmrig/xmrig/master/doc/gpg_keys/xmrig.asc -o xmrig-key.asc
    export GNUPGHOME; GNUPGHOME=$(mktemp -d)
    gpg --batch --import xmrig-key.asc >/dev/null 2>&1
    if ! gpg --batch --verify SHA256SUMS.sig SHA256SUMS 2>&1 | grep -q "Good signature"; then
      echo "Chữ ký xmrig KHÔNG hợp lệ. Dừng lại, không cài."; exit 1
    fi
    echo "   xmrig $XVER: chữ ký GPG hợp lệ."
  else
    echo "   (không có gpg: chỉ kiểm tra SHA256, không kiểm tra được chữ ký của nhà phát hành)"
  fi
  sha256sum -c SHA256SUMS --ignore-missing
  tar xzf "xmrig-$XVER-linux-static-x64.tar.gz"
  mkdir -p "$BASE/bin"; cp -r "xmrig-$XVER" "$BASE/bin/"
  cd "$HOME"; rm -rf "$TMP" "${GNUPGHOME:-}"
fi

# ---------- 4. SRBMiner-MULTI (GPU, Pearl → Kryptex) ----------
# Không dò hãng card: luôn cài, SRBMiner-MULTI tự tìm CUDA/ROCm/Level Zero lúc chạy.
# Nếu máy không có GPU phù hợp, monitor.py tự nhận ra (xem GPU_START_GRACE) và lùi dần, không báo lỗi lặp lại.
GPU_MINER_OK=0
if [ -d "$BASE/bin/srbminer" ]; then
  GPU_MINER_OK=1
elif [ "$(uname -m)" != "x86_64" ]; then
  echo "-- máy không phải x86_64, bỏ qua phần GPU (SRBMiner-MULTI chỉ có bản x86_64)."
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
  cd "$HOME"; rm -rf "$TMP"
fi

# ---------- 5. Mức công suất GPU "Khá mạnh" (chỉ card NVIDIA; card khác bỏ qua, vẫn đào ở xung mặc định) ----------
GPU_PL_SET=0
NVSMI="$(command -v nvidia-smi 2>/dev/null || true)"
if [ -n "$NVSMI" ] && "$NVSMI" -L >/dev/null 2>&1; then
  # Lấy đúng cặp số hợp lệ đầu tiên (nvidia-smi có thể in thêm dòng "N/A" cho thiết bị phụ phía sau)
  READ=$("$NVSMI" -q -d POWER 2>/dev/null | awk -F: '
    /Min Power Limit/{v=$2; gsub(/[^0-9.]/,"",v); if (v!="" && mn=="") mn=v}
    /Max Power Limit/{v=$2; gsub(/[^0-9.]/,"",v); if (v!="" && mx=="") mx=v}
    END{if (mn!="" && mx!="") printf "%d %d", mn, mx}')
  if [ -n "$READ" ]; then
    MN=$(echo "$READ" | cut -d' ' -f1); MX=$(echo "$READ" | cut -d' ' -f2)
    if [ "$MX" -gt "$MN" ] 2>/dev/null; then
      GPU_PL_MID=$(( MN + (MX - MN) * 3 / 4 ))   # "Khá mạnh": 75% khoảng công suất — cao hơn mức vừa, thấp hơn tối đa
      echo "-- GPU NVIDIA: công suất $MN-$MX W, đặt mức đào ở ${GPU_PL_MID} W"
      OK=0
      if [ "$(id -u)" -eq 0 ]; then
        OK=1   # chạy bằng root thì tự chỉnh được, không cần sudoers
      elif command -v sudo >/dev/null 2>&1 && command -v visudo >/dev/null 2>&1; then
        TMP_SUDOERS=$(mktemp)
        echo "$USER ALL=(root) NOPASSWD: $NVSMI -pl $GPU_PL_MID, $NVSMI -pl $MX" > "$TMP_SUDOERS"
        if visudo -cf "$TMP_SUDOERS" >/dev/null 2>&1 && sudo install -m 440 -o root -g root "$TMP_SUDOERS" /etc/sudoers.d/compute-sched; then OK=1; fi
        rm -f "$TMP_SUDOERS"
      fi
      if [ "$OK" = 1 ]; then
        printf 'GPU_PL_MID=%s\nGPU_PL_MAX=%s\n' "$GPU_PL_MID" "$MX" >> "$BASE/env"; GPU_PL_SET=1
      else
        echo "   (không ghi được quyền chỉnh công suất GPU — vẫn đào, chỉ là ở xung mặc định)"
      fi
    fi
  fi
fi

# ---------- 6. Hugepages (một lần, cần root; bỏ qua nếu máy ít RAM hoặc không chỉnh được) ----------
MEM_KB=$(awk '/MemTotal/{print $2}' /proc/meminfo)
if [ "$MEM_KB" -gt 6000000 ] 2>/dev/null; then
  if [ "$(cat /proc/sys/vm/nr_hugepages 2>/dev/null || echo 0)" -lt 1280 ]; then
    echo "-- bật hugepages…"
    { echo 'vm.nr_hugepages=1280' | as_root tee /etc/sysctl.d/90-compute-sched-hugepages.conf >/dev/null \
      && as_root sysctl -w vm.nr_hugepages=1280 >/dev/null; } 2>/dev/null \
      || echo "   (không bật được hugepages — vẫn chạy, chỉ chậm hơn một chút)"
  fi
else
  echo "-- máy ít RAM, bỏ qua hugepages."
fi

# ---------- 7. Chạy nền + tự chạy khi bật máy ----------
# Ưu tiên systemd (user). Không có systemd (container, WSL1, Alpine...) thì dùng cron @reboot.
RUN_MODE=""
if command -v systemctl >/dev/null 2>&1; then
  as_root loginctl enable-linger "$USER" >/dev/null 2>&1 || true
  [ -z "${XDG_RUNTIME_DIR:-}" ] && [ -d "/run/user/$(id -u)" ] && export XDG_RUNTIME_DIR="/run/user/$(id -u)"
  if systemctl --user show-environment >/dev/null 2>&1; then
    mkdir -p "$HOME/.config/systemd/user"
    cat > "$HOME/.config/systemd/user/compute-sched.service" <<EOF
[Unit]
Description=Background compute scheduler — owner-authorized GPU/CPU jobs; see ~/.compute-sched/README.md
After=network-online.target

[Service]
EnvironmentFile=$BASE/env
ExecStart=$(command -v python3) $BASE/monitor.py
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
    RUN_MODE="systemd"
  fi
fi

if [ -z "$RUN_MODE" ]; then
  echo "-- không dùng được systemd (user) trên máy này, chuyển sang cron + chạy nền."
  command -v crontab >/dev/null 2>&1 || install_pkgs cron >/dev/null 2>&1 || true
  [ -x /etc/init.d/cron ] && as_root /etc/init.d/cron start >/dev/null 2>&1 || true
  PY="$(command -v python3)"
  CMD="nice -n 19 $PY $BASE/monitor.py >> $BASE/data/monitor.out 2>&1"
  pkill -f "$BASE/monitor.py" >/dev/null 2>&1 || true
  if command -v crontab >/dev/null 2>&1; then
    { crontab -l 2>/dev/null | grep -v "compute-sched" || true; echo "@reboot $CMD # compute-sched"; } | crontab -
    RUN_MODE="cron"
  else
    RUN_MODE="manual"
  fi
  if command -v setsid >/dev/null 2>&1; then setsid nohup bash -c "$CMD" >/dev/null 2>&1 < /dev/null &
  else nohup bash -c "$CMD" >/dev/null 2>&1 < /dev/null & fi
fi

echo
echo "== Xong. Máy '$TAG':"
echo "   CPU: luôn chạy (Monero → Kryptex)."
if [ "$GPU_MINER_OK" = 1 ]; then
  echo "   GPU: đã cài; monitor.py sẽ tự dò card lúc chạy (SRBMiner tự tìm CUDA/ROCm/Level Zero)."
  [ "$GPU_PL_SET" = 1 ] && echo "   Công suất GPU: đặt ở mức 'Khá mạnh' khi đang đào, tự trả về mặc định khi nhường máy."
else
  echo "   GPU: chưa cài được (xem thông báo ở trên). Chỉ CPU chạy, không ảnh hưởng gì."
fi
case "$RUN_MODE" in
  systemd) echo "   Trạng thái: systemctl --user status compute-sched.service";;
  cron)    echo "   Tự chạy lại mỗi lần bật máy qua cron (@reboot). Dừng: crontab -e rồi xóa dòng 'compute-sched', pkill -f monitor.py";;
  manual)  echo "   ⚠ Không có systemd lẫn cron: đang chạy nhưng sẽ KHÔNG tự chạy lại sau khi khởi động lại máy."
           echo "     Chạy lại bằng: nohup python3 $BASE/monitor.py &";;
esac
echo "   Nhật ký: tail -f $BASE/data/monitor.log"
