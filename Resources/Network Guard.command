#!/bin/zsh

set -euo pipefail

FIREWALL="/usr/libexec/ApplicationFirewall/socketfilterfw"
NETWORKSETUP="/usr/sbin/networksetup"
PYTHON_APP="$(/bin/realpath /opt/homebrew/opt/python@3.14/Frameworks/Python.framework/Versions/Current/Resources/Python.app)"
MARIADB="$(/bin/realpath /opt/homebrew/opt/mariadb/bin/mariadbd)"
SSH="/usr/bin/ssh"
SMBD="/usr/sbin/smbd"
EXPIRY_FILE="/var/run/nihar-network-guard-expiry"
LOG_FILE="/var/log/nihar-network-guard.log"
SCRIPT_PATH="${0:A}"
NETWORK_STATE_DIR="/Library/Application Support/Network Guard"
NETWORK_STATE_FILE="$NETWORK_STATE_DIR/iphone-fallback-state"
NETWORK_LOCK_DIR="/var/run/nihar-network-guard-route.lock"
NETWORK_LOCK_HELD=0

typeset NG_TOKEN=""
typeset NG_EXPIRES="0"
typeset NG_IPHONE_SERVICE=""
typeset NG_IPHONE_DEVICE=""
typeset -a NG_SAVED_ORDER=()

console_user="$(/usr/bin/stat -f '%Su' /dev/console 2>/dev/null || true)"
if [[ -z "$console_user" || "$console_user" == "root" || "$console_user" == "loginwindow" ]]; then
  console_user="${SUDO_USER:-${USER:-}}"
fi
console_home="$(/usr/bin/dscl . -read "/Users/$console_user" NFSHomeDirectory 2>/dev/null | /usr/bin/awk '{print $2}')"
[[ -n "$console_home" ]] || console_home="${HOME:-}"
SHARE_NAME="$(/usr/sbin/sharing -l | /usr/bin/awk -v target="$console_home/Public" '
  /^[[:space:]]*name:/ {
    name = $0
    sub(/^[[:space:]]*name:[[:space:]]*/, "", name)
  }
  /^[[:space:]]*path:/ {
    path = $0
    sub(/^[[:space:]]*path:[[:space:]]*/, "", path)
    if (path == target) {
      print name
      exit
    }
  }
')"
SHARE_NAME_SHELL="${(q)SHARE_NAME}"

run_as_admin() {
  /usr/bin/osascript \
    -e 'on run argv' \
    -e 'do shell script (item 1 of argv) with administrator privileges' \
    -e 'end run' \
    "$1"
}

run_self_as_admin() {
  local command argument
  command="/bin/zsh ${(q)SCRIPT_PATH}"
  for argument in "$@"; do
    command+=" ${(q)argument}"
  done
  run_as_admin "$command"
}

notify_result() {
  /usr/bin/osascript \
    -e 'on run argv' \
    -e 'display dialog (item 1 of argv) with title "Network Guard" buttons {"OK"} default button "OK"' \
    -e 'end run' \
    "$1"
}

ordered_services_from_output() {
  /usr/bin/awk '
    /^\([0-9]+\) / {
      service = $0
      sub(/^\([0-9]+\) /, "", service)
      print service
    }
  '
}

service_record_for_hardware_port() {
  local wanted_port="$1"
  /usr/bin/awk -v wanted="$wanted_port" '
    /^\([0-9]+\) / {
      service = $0
      sub(/^\([0-9]+\) /, "", service)
    }
    /^\(Hardware Port: / {
      record = $0
      sub(/^\(Hardware Port: /, "", record)
      sub(/\)$/, "", record)
      separator = index(record, ", Device: ")
      if (separator > 0) {
        port = substr(record, 1, separator - 1)
        device = substr(record, separator + 10)
        if (port == wanted) {
          print service "\t" device
          exit
        }
      }
    }
  '
}

device_for_service_from_output() {
  local wanted_service="$1"
  /usr/bin/awk -v wanted="$wanted_service" '
    /^\([0-9]+\) / {
      service = $0
      sub(/^\([0-9]+\) /, "", service)
    }
    /^\(Hardware Port: / && service == wanted {
      record = $0
      sub(/^.*Device: /, "", record)
      sub(/\)$/, "", record)
      print record
      exit
    }
  '
}

interface_is_active() {
  local device="$1"
  local details
  [[ -n "$device" ]] || return 1
  details="$(/sbin/ifconfig "$device" 2>/dev/null)" || return 1
  /usr/bin/grep -q 'status: active' <<<"$details" || return 1
  /usr/bin/grep -Eq '^[[:space:]]*inet [0-9]' <<<"$details"
}

load_network_state() {
  NG_TOKEN=""
  NG_EXPIRES="0"
  NG_IPHONE_SERVICE=""
  NG_IPHONE_DEVICE=""
  NG_SAVED_ORDER=()

  [[ -r "$NETWORK_STATE_FILE" ]] || return 1
  source "$NETWORK_STATE_FILE" || return 1
  [[ "$NG_TOKEN" =~ '^[A-Za-z0-9-]+$' ]] || return 1
  [[ "$NG_EXPIRES" == <-> ]] || return 1
  [[ -n "$NG_IPHONE_SERVICE" && -n "$NG_IPHONE_DEVICE" ]] || return 1
  (( ${#NG_SAVED_ORDER[@]} > 0 ))
}

write_network_state() {
  local token="$1"
  local expires="$2"
  local iphone_service="$3"
  local iphone_device="$4"
  local temporary service
  shift 4
  local -a saved_order=("$@")

  /usr/bin/install -d -o root -g wheel -m 755 "$NETWORK_STATE_DIR"
  temporary="$(/usr/bin/mktemp "$NETWORK_STATE_DIR/.iphone-fallback.XXXXXX")"
  {
    print -r -- "NG_TOKEN=${(q)token}"
    print -r -- "NG_EXPIRES=${(q)expires}"
    print -r -- "NG_IPHONE_SERVICE=${(q)iphone_service}"
    print -r -- "NG_IPHONE_DEVICE=${(q)iphone_device}"
    print -r -- "NG_SAVED_ORDER=("
    for service in "${saved_order[@]}"; do
      print -r -- "  ${(q)service}"
    done
    print -r -- ")"
  } > "$temporary"
  /bin/chmod 644 "$temporary"
  /bin/mv -f "$temporary" "$NETWORK_STATE_FILE"
}

release_network_lock() {
  local owner=""
  (( NETWORK_LOCK_HELD )) || return 0
  owner="$(/bin/cat "$NETWORK_LOCK_DIR/pid" 2>/dev/null || true)"
  if [[ "$owner" == "$$" ]]; then
    /bin/rm -f "$NETWORK_LOCK_DIR/pid"
    /bin/rmdir "$NETWORK_LOCK_DIR" 2>/dev/null || true
  fi
  NETWORK_LOCK_HELD=0
}

acquire_network_lock() {
  local attempt owner
  for attempt in {1..40}; do
    if /bin/mkdir "$NETWORK_LOCK_DIR" 2>/dev/null; then
      /bin/echo "$$" > "$NETWORK_LOCK_DIR/pid"
      NETWORK_LOCK_HELD=1
      return 0
    fi

    owner="$(/bin/cat "$NETWORK_LOCK_DIR/pid" 2>/dev/null || true)"
    if [[ -n "$owner" ]] && ! /bin/kill -0 "$owner" 2>/dev/null; then
      /bin/rm -f "$NETWORK_LOCK_DIR/pid"
      /bin/rmdir "$NETWORK_LOCK_DIR" 2>/dev/null || true
    fi
    /bin/sleep 0.1
  done
  return 1
}

array_contains() {
  local wanted="$1"
  shift
  local value
  for value in "$@"; do
    [[ "$value" == "$wanted" ]] && return 0
  done
  return 1
}

restore_network_locked() {
  local expected_token="${1:-}"
  local order_output service
  local -a current_order restored_order

  if ! load_network_state; then
    /bin/echo "No saved iPhone fallback is active."
    return 0
  fi
  if [[ -n "$expected_token" && "$expected_token" != "$NG_TOKEN" ]]; then
    return 3
  fi

  order_output="$($NETWORKSETUP -listnetworkserviceorder)"
  current_order=("${(@f)$(print -r -- "$order_output" | ordered_services_from_output)}")
  restored_order=()

  for service in "${NG_SAVED_ORDER[@]}"; do
    if array_contains "$service" "${current_order[@]}"; then
      restored_order+=("$service")
    fi
  done
  for service in "${current_order[@]}"; do
    if ! array_contains "$service" "${restored_order[@]}"; then
      restored_order+=("$service")
    fi
  done
  (( ${#restored_order[@]} > 0 )) || {
    /bin/echo "Network Guard could not reconstruct the prior network-service order." >&2
    return 1
  }

  if ! "$NETWORKSETUP" -ordernetworkservices "${restored_order[@]}"; then
    /bin/echo "Network Guard could not restore the prior network-service order." >&2
    return 1
  fi
  /bin/rm -f "$NETWORK_STATE_FILE"
  /bin/echo "$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ) iPhone fallback restored prior network order" >> "$LOG_FILE"
  /bin/echo "The prior network-service order has been restored."
}

restore_network_root() {
  [[ "$EUID" -eq 0 ]] || {
    /bin/echo "Administrator privileges are required." >&2
    return 1
  }
  acquire_network_lock || {
    /bin/echo "Network Guard could not acquire its routing lock." >&2
    return 1
  }
  trap release_network_lock EXIT INT TERM
  restore_network_locked "${1:-}"
}

iphone_fallback_root() {
  local duration="$1"
  local order_output iphone_record iphone_service iphone_device enabled now expires token service first_service
  local -a current_order saved_order new_order

  [[ "$EUID" -eq 0 ]] || {
    /bin/echo "Administrator privileges are required." >&2
    return 1
  }
  [[ "$duration" == <-> ]] && (( duration >= 60 && duration <= 86400 )) || {
    /bin/echo "Fallback duration must be between 60 and 86400 seconds." >&2
    return 2
  }

  order_output="$($NETWORKSETUP -listnetworkserviceorder)"
  iphone_record="$(print -r -- "$order_output" | service_record_for_hardware_port "iPhone USB")"
  [[ -n "$iphone_record" ]] || {
    /bin/echo "No iPhone USB network service was found." >&2
    return 1
  }
  iphone_service="${iphone_record%%$'\t'*}"
  iphone_device="${iphone_record#*$'\t'}"
  enabled="$($NETWORKSETUP -getnetworkserviceenabled "$iphone_service" 2>/dev/null || true)"
  [[ "$enabled" == "Enabled" ]] || {
    /bin/echo "The iPhone USB network service is disabled." >&2
    return 1
  }
  interface_is_active "$iphone_device" || {
    /bin/echo "Connect and trust the iPhone over USB, enable Personal Hotspot, and try again." >&2
    return 1
  }

  acquire_network_lock || {
    /bin/echo "Network Guard could not acquire its routing lock." >&2
    return 1
  }
  trap release_network_lock EXIT INT TERM

  now="$(/bin/date +%s)"
  if load_network_state && (( NG_EXPIRES > now )); then
    saved_order=("${NG_SAVED_ORDER[@]}")
  else
    if [[ -e "$NETWORK_STATE_FILE" ]]; then
      restore_network_locked || return 1
      order_output="$($NETWORKSETUP -listnetworkserviceorder)"
    fi
    saved_order=("${(@f)$(print -r -- "$order_output" | ordered_services_from_output)}")
  fi

  current_order=("${(@f)$(print -r -- "$order_output" | ordered_services_from_output)}")
  (( ${#current_order[@]} > 0 )) || {
    /bin/echo "No network services were available to reorder." >&2
    return 1
  }
  new_order=("$iphone_service")
  for service in "${current_order[@]}"; do
    [[ "$service" == "$iphone_service" ]] || new_order+=("$service")
  done

  expires=$(( now + duration ))
  token="$(/usr/bin/uuidgen)"
  write_network_state "$token" "$expires" "$iphone_service" "$iphone_device" "${saved_order[@]}"

  if ! "$NETWORKSETUP" -ordernetworkservices "${new_order[@]}"; then
    "$NETWORKSETUP" -ordernetworkservices "${saved_order[@]}" >/dev/null 2>&1 || true
    /bin/rm -f "$NETWORK_STATE_FILE"
    /bin/echo "Network Guard could not make iPhone USB the primary service." >&2
    return 1
  fi
  first_service="$(print -r -- "$($NETWORKSETUP -listnetworkserviceorder)" | ordered_services_from_output | /usr/bin/head -n 1)"
  if [[ "$first_service" != "$iphone_service" ]]; then
    "$NETWORKSETUP" -ordernetworkservices "${saved_order[@]}" >/dev/null 2>&1 || true
    /bin/rm -f "$NETWORK_STATE_FILE"
    /bin/echo "Network Guard could not verify the iPhone USB priority change." >&2
    return 1
  fi

  /bin/echo "$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ) iPhone fallback enabled until $expires" >> "$LOG_FILE"
  /usr/bin/nohup /bin/zsh "$SCRIPT_PATH" --watch-network-root "$token" </dev/null >/dev/null 2>&1 &!
  /bin/echo "iPhone USB is the primary connection for $(( (duration + 59) / 60 )) minutes. WARP settings were not changed."
}

watch_network_root() {
  local expected_token="$1"
  local now reason
  [[ "$EUID" -eq 0 ]] || return 1
  [[ "$expected_token" =~ '^[A-Za-z0-9-]+$' ]] || return 2

  while true; do
    /bin/sleep 5
    acquire_network_lock || continue
    if ! load_network_state || [[ "$NG_TOKEN" != "$expected_token" ]]; then
      release_network_lock
      return 0
    fi

    now="$(/bin/date +%s)"
    reason=""
    if (( NG_EXPIRES <= now )); then
      reason="expired"
    elif ! interface_is_active "$NG_IPHONE_DEVICE"; then
      reason="iPhone USB disconnected"
    fi

    if [[ -n "$reason" ]]; then
      if restore_network_locked "$expected_token" >/dev/null; then
        /bin/echo "$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ) iPhone fallback auto-restored: $reason" >> "$LOG_FILE"
      fi
      release_network_lock
      return 0
    fi
    release_network_lock
  done
}

network_status_text() {
  local order_output iphone_record wifi_record iphone_service iphone_device wifi_service wifi_device
  local iphone_active=0 wifi_active=0 fallback_status="inactive" fallback_minutes=0
  local primary_kind="unavailable" primary_name="Unavailable" service device now
  local -a current_order

  order_output="$($NETWORKSETUP -listnetworkserviceorder)"
  iphone_record="$(print -r -- "$order_output" | service_record_for_hardware_port "iPhone USB")"
  wifi_record="$(print -r -- "$order_output" | service_record_for_hardware_port "Wi-Fi")"

  if [[ -n "$iphone_record" ]]; then
    iphone_service="${iphone_record%%$'\t'*}"
    iphone_device="${iphone_record#*$'\t'}"
    interface_is_active "$iphone_device" && iphone_active=1
  else
    iphone_service=""
    iphone_device=""
  fi
  if [[ -n "$wifi_record" ]]; then
    wifi_service="${wifi_record%%$'\t'*}"
    wifi_device="${wifi_record#*$'\t'}"
    interface_is_active "$wifi_device" && wifi_active=1
  else
    wifi_service=""
    wifi_device=""
  fi

  current_order=("${(@f)$(print -r -- "$order_output" | ordered_services_from_output)}")
  for service in "${current_order[@]}"; do
    device="$(print -r -- "$order_output" | device_for_service_from_output "$service")"
    if interface_is_active "$device"; then
      primary_name="$service"
      if [[ "$service" == "$iphone_service" ]]; then
        primary_kind="iphone"
      elif [[ "$service" == "$wifi_service" ]]; then
        primary_kind="wifi"
      else
        primary_kind="other"
      fi
      break
    fi
  done

  now="$(/bin/date +%s)"
  if load_network_state; then
    if (( NG_EXPIRES > now )) && interface_is_active "$NG_IPHONE_DEVICE"; then
      fallback_status="active"
      fallback_minutes=$(( (NG_EXPIRES - now + 59) / 60 ))
    else
      fallback_status="stale"
    fi
  fi

  cat <<STATUS
primary_kind=$primary_kind
primary_name=$primary_name
wifi_active=$wifi_active
iphone_active=$iphone_active
fallback_status=$fallback_status
fallback_minutes=$fallback_minutes
STATUS
}

protected_commands() {
  cat <<ROOT
set -eu
"$FIREWALL" --setglobalstate on
"$FIREWALL" --setstealthmode on
"$FIREWALL" --blockapp "$PYTHON_APP"
"$FIREWALL" --blockapp "$MARIADB"
"$FIREWALL" --blockapp "$SSH"
"$FIREWALL" --blockapp "$SMBD"
if [ -n $SHARE_NAME_SHELL ] && /usr/sbin/sharing -l | /usr/bin/grep -Fq -- $SHARE_NAME_SHELL; then
  /usr/sbin/sharing -e $SHARE_NAME_SHELL -g 000 -R 1 -E 1
fi
/bin/echo 0 > "$EXPIRY_FILE"
/bin/echo "\$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ) protected mode enabled" >> "$LOG_FILE"
ROOT
}

developer_commands() {
  cat <<ROOT
set -eu
"$FIREWALL" --setglobalstate on
"$FIREWALL" --setstealthmode on
"$FIREWALL" --unblockapp "$PYTHON_APP"
"$FIREWALL" --unblockapp "$MARIADB"
"$FIREWALL" --unblockapp "$SSH"
"$FIREWALL" --blockapp "$SMBD"
if [ -n $SHARE_NAME_SHELL ] && /usr/sbin/sharing -l | /usr/bin/grep -Fq -- $SHARE_NAME_SHELL; then
  /usr/sbin/sharing -e $SHARE_NAME_SHELL -g 000 -R 1 -E 1
fi
expires=\$((\$(/bin/date +%s) + 3600))
/bin/echo "\$expires" > "$EXPIRY_FILE"
/bin/echo "\$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ) developer sharing enabled until \$expires" >> "$LOG_FILE"
/usr/bin/nohup /bin/sh -c '
  /bin/sleep 3600
  now=\$(/bin/date +%s)
  expires=\$(/bin/cat "$EXPIRY_FILE" 2>/dev/null || /bin/echo 0)
  if [ "\$expires" -ne 0 ] && [ "\$expires" -le "\$now" ]; then
    "$FIREWALL" --setglobalstate on
    "$FIREWALL" --setstealthmode on
    "$FIREWALL" --blockapp "$PYTHON_APP"
    "$FIREWALL" --blockapp "$MARIADB"
    "$FIREWALL" --blockapp "$SSH"
    "$FIREWALL" --blockapp "$SMBD"
    /bin/echo 0 > "$EXPIRY_FILE"
    /bin/echo "\$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ) automatic protection restored" >> "$LOG_FILE"
  fi
' >/dev/null 2>&1 &
ROOT
}

status_text() {
  local firewall_state stealth_state python_state mariadb_state ssh_state smb_state share_state expiry now remaining

  firewall_state="$($FIREWALL --getglobalstate 2>&1)"
  stealth_state="$($FIREWALL --getstealthmode 2>&1)"
  python_state="$($FIREWALL --getappblocked "$PYTHON_APP" 2>&1)"
  mariadb_state="$($FIREWALL --getappblocked "$MARIADB" 2>&1)"
  ssh_state="$($FIREWALL --getappblocked "$SSH" 2>&1)"
  smb_state="$($FIREWALL --getappblocked "$SMBD" 2>&1)"
  if [[ -n "$SHARE_NAME" ]]; then
    share_state="$(/usr/sbin/sharing -l | /usr/bin/awk -v wanted="$SHARE_NAME" '
      /^[[:space:]]*name:/ {
        name = $0
        sub(/^[[:space:]]*name:[[:space:]]*/, "", name)
        matched = (name == wanted)
      }
      matched && /guest access:/ { print; exit }
    ')"
  else
    share_state=$'\t\tguest access:\t0 (no Public-folder share)'
  fi

  expiry="$(/bin/cat "$EXPIRY_FILE" 2>/dev/null || /bin/echo 0)"
  now="$(/bin/date +%s)"
  remaining=0
  if [[ "$expiry" == <-> ]] && (( expiry > now )); then
    remaining=$(( (expiry - now + 59) / 60 ))
  fi

  cat <<STATUS
$firewall_state
$stealth_state

Python: $python_state
MariaDB: $mariadb_state
Local development forwarding: $ssh_state
SMB: $smb_state
SMB $share_state

Developer-sharing time remaining: ${remaining} minutes
STATUS
}

quiet=0

case "${1:-}" in
  --iphone-fallback-root)
    iphone_fallback_root "${2:-}"
    exit $?
    ;;
  --restore-network-root)
    restore_network_root "${2:-}"
    exit $?
    ;;
  --watch-network-root)
    watch_network_root "${2:-}"
    exit $?
    ;;
  --iphone-fallback-quiet)
    duration="${2:-3600}"
    [[ "$duration" == <-> ]] && (( duration >= 60 && duration <= 86400 )) || {
      /bin/echo "Fallback duration must be between 60 and 86400 seconds." >&2
      exit 2
    }
    iphone_status="$(network_status_text)"
    if ! /usr/bin/grep -q '^iphone_active=1$' <<<"$iphone_status"; then
      /bin/echo "Connect and trust the iPhone over USB, enable Personal Hotspot, and try again." >&2
      exit 1
    fi
    run_self_as_admin --iphone-fallback-root "$duration"
    exit $?
    ;;
  --restore-network-quiet)
    if [[ ! -e "$NETWORK_STATE_FILE" ]]; then
      /bin/echo "No saved iPhone fallback is active."
      exit 0
    fi
    run_self_as_admin --restore-network-root
    exit $?
    ;;
  --network-status-plain)
    network_status_text
    exit 0
    ;;
  --protect)
    choice="Protect Now"
    ;;
  --protect-quiet)
    choice="Protect Now"
    quiet=1
    ;;
  --developer)
    choice="Share 60 Minutes"
    ;;
  --developer-quiet)
    choice="Share 60 Minutes"
    quiet=1
    ;;
  --status)
    choice="Status"
    ;;
  --status-plain)
    status_text
    exit 0
    ;;
  "")
    choice="$(/usr/bin/osascript \
      -e 'display dialog "Protected mode blocks inbound access to local development servers while preserving localhost access. Developer Sharing temporarily permits Python, MariaDB, and local container ports for LAN device testing." with title "Network Guard" buttons {"Status", "Share 60 Minutes", "Protect Now"} default button "Protect Now"' \
      -e 'button returned of result')"
    ;;
  *)
    /bin/echo "Usage: $0 [--protect|--protect-quiet|--developer|--developer-quiet|--status|--status-plain|--iphone-fallback-quiet seconds|--restore-network-quiet|--network-status-plain]" >&2
    exit 2
    ;;
esac

case "$choice" in
  "Protect Now")
    run_as_admin "$(protected_commands)" >/dev/null
    message="Protected mode is active. Localhost development still works, and inbound LAN access to Python, MariaDB, local container forwarding, and SMB is blocked."
    if (( quiet )); then
      /bin/echo "$message"
    else
      notify_result "$message"
    fi
    ;;
  "Share 60 Minutes")
    if ! run_as_admin "$(developer_commands)" >/dev/null; then
      message="Developer sharing was not enabled. Existing firewall settings were left in place."
      if (( quiet )); then
        /bin/echo "$message" >&2
      else
        notify_result "$message"
      fi
      exit 1
    fi
    message="Developer sharing is active for 60 minutes. Guest SMB remains disabled. Protected mode will return automatically."
    if (( quiet )); then
      /bin/echo "$message"
    else
      notify_result "$message"
    fi
    ;;
  "Status")
    message="$(status_text)"
    if (( quiet )); then
      /bin/echo "$message"
    else
      notify_result "$message"
    fi
    ;;
esac
