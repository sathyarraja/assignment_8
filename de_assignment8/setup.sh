#!/usr/bin/env bash
# =============================================================================
# setup.sh — Environment setup (Linux + macOS compatible)
# Usage:
#   bash setup.sh            # auto-detect OS, use sensible defaults
#   bash setup.sh --local    # force user-local install (~/ paths, no sudo)
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ── Detect OS ─────────────────────────────────────────────────────────────────
OS="$(uname -s)"
IS_MAC=false
[[ "$OS" == "Darwin" ]] && IS_MAC=true

print_header() {
  echo ""
  echo "╔══════════════════════════════════════════════════════╗"
  printf "║  %-52s║\n" "$1"
  echo "╚══════════════════════════════════════════════════════╝"
}

# ── On macOS, NEVER use sudo — everything goes under ~/de_platform ────────────
if $IS_MAC || [[ "${1:-}" == "--local" ]]; then
  SUDO=""
  BASE_DIR="$HOME/de_platform"
  INSTALL_DIR="$BASE_DIR/scripts"
  DATA_BASE="$BASE_DIR/data"
  LOG_DIR="$BASE_DIR/logs"
  RUN_DIR="$BASE_DIR/run"
  echo "🍎 macOS detected — installing to $BASE_DIR (no sudo needed)"
else
  BASE_DIR=""
  INSTALL_DIR="/opt/etl"
  DATA_BASE="/data"
  LOG_DIR="/var/log/de_platform"
  RUN_DIR="/var/run/de_platform"
  if [[ $EUID -ne 0 ]]; then
    SUDO="sudo"
    echo "ℹ️  Linux: will use sudo for system paths"
  else
    SUDO=""
  fi
fi

export INSTALL_DIR DATA_BASE LOG_DIR RUN_DIR

# =============================================================================
print_header "Step 1: Detect package manager"
# =============================================================================
if $IS_MAC; then
  if ! command -v brew &>/dev/null; then
    echo "❌ Homebrew not found. Install it first:"
    echo '   /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"'
    exit 1
  fi
  # On macOS brew MUST NOT be run with sudo
  PKG_INSTALL="brew install"
  PKG_MGR="brew"
elif command -v apt-get &>/dev/null; then
  PKG_MGR="apt-get"; PKG_INSTALL="$SUDO apt-get install -y"
  $SUDO apt-get update -qq 2>/dev/null || true
elif command -v yum &>/dev/null; then
  PKG_MGR="yum";  PKG_INSTALL="$SUDO yum install -y"
elif command -v dnf &>/dev/null; then
  PKG_MGR="dnf";  PKG_INSTALL="$SUDO dnf install -y"
else
  echo "❌ No supported package manager (brew/apt/yum/dnf)"; exit 1
fi
echo "✅ Package manager: $PKG_MGR"

# =============================================================================
print_header "Step 2: Install dependencies"
# =============================================================================
install_pkg() {
  local tool="$1"
  local pkg="${2:-$1}"
  if command -v "$tool" &>/dev/null; then
    echo "✅ Already installed: $tool"
  else
    echo "   Installing $pkg..."
    $PKG_INSTALL "$pkg" 2>/dev/null && echo "✅ Installed: $pkg" \
      || echo "⚠️  Could not install $pkg — skipping"
  fi
}

if $IS_MAC; then
  install_pkg curl     curl
  install_pkg wget     wget
  install_pkg jq       jq
  install_pkg parallel parallel
  install_pkg psql     postgresql
  install_pkg htop     htop
  install_pkg nc       netcat

  # GNU coreutils: gives us gdate (Linux-compatible date)
  if ! command -v gdate &>/dev/null; then
    echo "   Installing GNU coreutils (gdate, gstat, gsort…)"
    brew install coreutils && echo "✅ Installed: coreutils" \
      || echo "⚠️  Could not install coreutils"
  else
    echo "✅ Already installed: coreutils (gdate)"
  fi

  # GNU sed: -i behaves like Linux
  if ! command -v gsed &>/dev/null; then
    echo "   Installing gnu-sed…"
    brew install gnu-sed && echo "✅ Installed: gnu-sed" \
      || echo "⚠️  Could not install gnu-sed"
  else
    echo "✅ Already installed: gnu-sed"
  fi

  # msmtp as mailutils replacement
  if ! command -v mail &>/dev/null && ! command -v msmtp &>/dev/null; then
    brew install msmtp && echo "✅ Installed: msmtp" \
      || echo "⚠️  Could not install msmtp"
  else
    echo "✅ Mail command available"
  fi
else
  install_pkg curl    curl
  install_pkg wget    wget
  install_pkg jq      jq
  install_pkg parallel parallel
  install_pkg psql    postgresql-client
  install_pkg htop    htop
  install_pkg mail    mailutils
  install_pkg nc      netcat-openbsd
fi

# =============================================================================
print_header "Step 3: Create directory structure"
# =============================================================================
DIRS=(
  "$DATA_BASE/raw"
  "$DATA_BASE/staging"
  "$DATA_BASE/output"
  "$DATA_BASE/archive/raw"
  "$DATA_BASE/backups"
  "$LOG_DIR"
  "$INSTALL_DIR/ingestion"
  "$INSTALL_DIR/processing"
  "$INSTALL_DIR/monitoring"
  "$INSTALL_DIR/utils"
  "$INSTALL_DIR/config"
  "$RUN_DIR"
  "/tmp/cron_heartbeats"
)

for dir in "${DIRS[@]}"; do
  $SUDO mkdir -p "$dir" && echo "✅ $dir"
done

# =============================================================================
print_header "Step 4: Copy scripts"
# =============================================================================
$SUDO cp -r "$SCRIPT_DIR/ingestion/."  "$INSTALL_DIR/ingestion/"
$SUDO cp -r "$SCRIPT_DIR/processing/." "$INSTALL_DIR/processing/"
$SUDO cp -r "$SCRIPT_DIR/monitoring/." "$INSTALL_DIR/monitoring/"
$SUDO cp -r "$SCRIPT_DIR/utils/."      "$INSTALL_DIR/utils/"
$SUDO cp -r "$SCRIPT_DIR/config/."     "$INSTALL_DIR/config/"
echo "✅ Scripts copied to $INSTALL_DIR"

# =============================================================================
print_header "Step 5: Set permissions"
# =============================================================================
$SUDO find "$INSTALL_DIR" -name "*.sh" -exec chmod 755 {} \;
echo "✅ Scripts → 755 (rwxr-xr-x)"
$SUDO find "$DATA_BASE"   -type d      -exec chmod 755 {} \;
echo "✅ Data dirs → 755"
$SUDO chmod 755 "$LOG_DIR"
echo "✅ Log dir → 755"
$SUDO find "$INSTALL_DIR/config" -type f -exec chmod 640 {} \;
echo "✅ Config files → 640"

# =============================================================================
print_header "Step 6: Patch .env paths for this machine"
# =============================================================================
ENV_FILE="$INSTALL_DIR/config/.env"

# Use macOS-safe sed (-i '' instead of -i)
SED_INPLACE=(-i '')
$IS_MAC || SED_INPLACE=(-i)

$SUDO sed "${SED_INPLACE[@]}" \
  -e "s|^DATA_RAW_DIR=.*|DATA_RAW_DIR=${DATA_BASE}/raw|" \
  -e "s|^DATA_STAGING_DIR=.*|DATA_STAGING_DIR=${DATA_BASE}/staging|" \
  -e "s|^DATA_OUTPUT_DIR=.*|DATA_OUTPUT_DIR=${DATA_BASE}/output|" \
  -e "s|^ARCHIVE_DIR=.*|ARCHIVE_DIR=${DATA_BASE}/archive|" \
  -e "s|^BACKUP_DIR=.*|BACKUP_DIR=${DATA_BASE}/backups|" \
  -e "s|^LOG_DIR=.*|LOG_DIR=${LOG_DIR}|" \
  -e "s|^LOG_FILE=.*|LOG_FILE=${LOG_DIR}/pipeline.log|" \
  "$ENV_FILE"

echo "✅ .env paths updated → $ENV_FILE"
echo "   ⚠️  Edit DB/API/SMTP credentials before running the pipeline"

# =============================================================================
print_header "Step 7: Apply macOS compatibility patches"
# =============================================================================
if $IS_MAC; then
  echo "   Patching scripts for macOS…"

  # ── 1. GNU date shim: makes 'date' behave like Linux ─────────────────────
  SHIM_DIR="$BASE_DIR/bin"
  mkdir -p "$SHIM_DIR"

  if command -v gdate &>/dev/null; then
    cat > "$SHIM_DIR/date" << 'SHIM'
#!/usr/bin/env bash
exec gdate "$@"
SHIM
    chmod +x "$SHIM_DIR/date"

    # Add shim to PATH inside every script
    find "$INSTALL_DIR" -name "*.sh" -print0 | \
      xargs -0 sed -i '' \
        "s|#!/usr/bin/env bash|#!/usr/bin/env bash\nexport PATH=\"${SHIM_DIR}:\$PATH\"|"
    echo "✅ GNU date shim → $SHIM_DIR/date"
  else
    echo "⚠️  gdate not found — run: brew install coreutils"
  fi

  # ── 2. stat: macOS uses -f%z, Linux uses -c%s ─────────────────────────────
  find "$INSTALL_DIR" -name "*.sh" -print0 | \
    xargs -0 sed -i '' 's/stat -c%s/stat -f%z/g'
  echo "✅ stat -c%s → stat -f%z"

  # ── 3. ps: remove Linux-only flags ───────────────────────────────────────
  find "$INSTALL_DIR" -name "*.sh" -print0 | \
    xargs -0 sed -i '' \
      -e 's/ps aux --sort=-%mem/ps aux -m/g' \
      -e 's/ps aux --sort=-%cpu/ps aux -r/g' \
      -e 's/ps -eo pid,etime,user,args --no-headers/ps -eo pid,etime,user,comm/g'
  echo "✅ ps flags patched"

  # ── 4. free -h: not on macOS — replace with vm_stat one-liner ─────────────
  find "$INSTALL_DIR" -name "*.sh" -print0 | \
    xargs -0 sed -i '' \
      "s|free -h|echo 'Memory:' \$(vm_stat \| awk '/Pages free/{printf \"Free: %.0fMB\", \$3*4096/1048576}')|g"
  echo "✅ free -h → vm_stat"

  # ── 5. /sbin/nologin → /usr/bin/false (macOS path) ────────────────────────
  find "$INSTALL_DIR" -name "*.sh" -print0 | \
    xargs -0 sed -i '' 's|/sbin/nologin|/usr/bin/false|g'
  echo "✅ /sbin/nologin → /usr/bin/false"

  # ── 6. useradd → dscl (macOS user creation) ──────────────────────────────
  find "$INSTALL_DIR" -name "*.sh" -print0 | \
    xargs -0 sed -i '' \
      's|useradd -r -s /sbin/nologin|dscl . -create /Users/etl_user 2>/dev/null \&\& echo|g'
  echo "✅ useradd → dscl"

else
  echo "✅ Linux — no macOS patches needed"
fi

# =============================================================================
print_header "Step 8: Install crontab"
# =============================================================================
if [[ -f "$SCRIPT_DIR/crontab" ]]; then
  sed \
    -e "s|/opt/etl|$INSTALL_DIR|g" \
    -e "s|/var/log/de_platform|$LOG_DIR|g" \
    -e "s|/data/|$DATA_BASE/|g" \
    -e "s|etl_user  |$(whoami)  |g" \
    "$SCRIPT_DIR/crontab" > /tmp/etl_crontab

  crontab /tmp/etl_crontab && \
    echo "✅ Crontab installed (verify: crontab -l)" || \
    echo "⚠️  Could not install crontab"
  rm -f /tmp/etl_crontab
fi

# =============================================================================
print_header "Step 9: Validate tool availability"
# =============================================================================
REQUIRED=(bash curl gzip awk sed grep jq)
OPTIONAL=(psql aws gsutil spark-submit parallel htop msmtp gdate)

echo "Required tools:"
for t in "${REQUIRED[@]}"; do
  command -v "$t" &>/dev/null && echo "  ✅ $t" || echo "  ❌ $t — MISSING"
done

echo "Optional tools:"
for t in "${OPTIONAL[@]}"; do
  command -v "$t" &>/dev/null && echo "  ✅ $t" || echo "  ⚠️  $t — not found"
done

# =============================================================================
print_header "✅  Setup Complete!"
# =============================================================================
echo ""
echo "  Platform  : $OS"
echo "  Scripts   : $INSTALL_DIR"
echo "  Data      : $DATA_BASE"
echo "  Logs      : $LOG_DIR"
echo ""
echo "  Quick start commands:"
echo ""
echo "  # 1. Edit your DB / API / email credentials:"
echo "  nano $INSTALL_DIR/config/.env"
echo ""
echo "  # 2. Test the full end-to-end pipeline:"
echo "  bash $INSTALL_DIR/processing/end_to_end_pipeline.sh"
echo ""
echo "  # 3. Demo all Part A Linux fundamentals:"
echo "  bash $INSTALL_DIR/utils/linux_fundamentals.sh all"
echo ""
echo "  # 4. Watch live logs:"
echo "  tail -f $LOG_DIR/pipeline.log"
echo ""
echo "  # 5. Open monitoring dashboard:"
echo "  bash $INSTALL_DIR/monitoring/dashboard.sh --once"
echo ""
echo "  # 6. See installed cron jobs:"
echo "  crontab -l"
echo ""
