#!/bin/bash
# s6 Service Restart Backoff Helper
# Implements exponential backoff to prevent crash loops

# This script should be sourced by service finish scripts
# Usage:
#   source /usr/local/lib/s6-restart-backoff.sh
#   handle_service_exit "service-name" $1 $2

RESTART_STATE_DIR="/data/.restart-state"
MAX_RESTART_ATTEMPTS="${MAX_RESTART_ATTEMPTS:-10}"
BACKOFF_MAX_SECONDS="${BACKOFF_MAX_SECONDS:-60}"
BACKOFF_RESET_SECONDS="${BACKOFF_RESET_SECONDS:-300}"  # Reset counter after 5 minutes of uptime

# Ensure state directory exists
mkdir -p "${RESTART_STATE_DIR}"

# Logging function
log_info() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [INFO] $*" >&2
}

log_warning() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [WARNING] $*" >&2
}

log_error() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [ERROR] $*" >&2
}

# Send Home Assistant notification for critical failures
send_ha_notification() {
    local service_name="$1"
    local message="$2"

    # Skip if not running under Home Assistant Supervisor
    if [ -z "${SUPERVISOR_TOKEN}" ]; then
        return 0
    fi

    local payload
    payload=$(cat <<EOF
{
  "title": "Service Failure: ${service_name}",
  "message": "${message}",
  "notification_id": "pki_service_failure_${service_name}"
}
EOF
)

    curl -s -X POST \
        -H "Authorization: Bearer ${SUPERVISOR_TOKEN}" \
        -H "Content-Type: application/json" \
        -d "${payload}" \
        "http://supervisor/core/api/services/persistent_notification/create" >/dev/null 2>&1
}

# Get restart count for service
get_restart_count() {
    local service_name="$1"
    local count_file="${RESTART_STATE_DIR}/${service_name}.count"

    if [ -f "${count_file}" ]; then
        cat "${count_file}"
    else
        echo "0"
    fi
}

# Increment restart count
increment_restart_count() {
    local service_name="$1"
    local count_file="${RESTART_STATE_DIR}/${service_name}.count"
    local timestamp_file="${RESTART_STATE_DIR}/${service_name}.timestamp"

    local count
    count=$(get_restart_count "${service_name}")
    count=$((count + 1))

    echo "${count}" > "${count_file}"
    date +%s > "${timestamp_file}"

    echo "${count}"
}

# Reset restart count (after successful long uptime)
reset_restart_count() {
    local service_name="$1"
    local count_file="${RESTART_STATE_DIR}/${service_name}.count"
    local timestamp_file="${RESTART_STATE_DIR}/${service_name}.timestamp"

    rm -f "${count_file}" "${timestamp_file}"
    log_info "${service_name}: Restart counter reset after successful uptime"
}

# Check if service should reset counter (long uptime)
check_reset_counter() {
    local service_name="$1"
    local timestamp_file="${RESTART_STATE_DIR}/${service_name}.timestamp"

    if [ ! -f "${timestamp_file}" ]; then
        return 1
    fi

    local last_restart
    last_restart=$(cat "${timestamp_file}")
    local current_time
    current_time=$(date +%s)
    local uptime
    uptime=$((current_time - last_restart))

    # If service ran for longer than reset threshold, reset counter
    if [ "${uptime}" -ge "${BACKOFF_RESET_SECONDS}" ]; then
        reset_restart_count "${service_name}"
        return 0
    fi

    return 1
}

# Calculate backoff delay (exponential with max)
calculate_backoff() {
    local restart_count="$1"

    # Exponential backoff: 2^(n-1) seconds, max BACKOFF_MAX_SECONDS
    local delay
    delay=$((2 ** (restart_count - 1)))

    if [ "${delay}" -gt "${BACKOFF_MAX_SECONDS}" ]; then
        delay="${BACKOFF_MAX_SECONDS}"
    fi

    echo "${delay}"
}

# Get exit reason description
get_exit_reason() {
    local exit_code="$1"
    local exit_signal="$2"

    # Check if killed by signal
    if [ "${exit_signal}" -ne 0 ] && [ "${exit_signal}" -ne 256 ]; then
        case "${exit_signal}" in
            1) echo "SIGHUP (hangup)" ;;
            2) echo "SIGINT (interrupt)" ;;
            9) echo "SIGKILL (killed)" ;;
            15) echo "SIGTERM (terminated)" ;;
            *) echo "signal ${exit_signal}" ;;
        esac
        return
    fi

    # Exit code reasons
    case "${exit_code}" in
        0) echo "clean exit" ;;
        1) echo "general error" ;;
        2) echo "misuse of shell command" ;;
        126) echo "command cannot execute" ;;
        127) echo "command not found" ;;
        128) echo "invalid exit argument" ;;
        130) echo "terminated by Ctrl+C" ;;
        137) echo "killed (SIGKILL)" ;;
        143) echo "terminated (SIGTERM)" ;;
        *) echo "exit code ${exit_code}" ;;
    esac
}

# Main handler function
# Usage: handle_service_exit <service_name> <exit_code> <exit_signal> [permanent_stop]
#   permanent_stop: "true" (default) — exit 125 after MAX_RESTART_ATTEMPTS
#                   "false"          — never exit 125; keep retrying at max backoff
handle_service_exit() {
    local service_name="$1"
    local exit_code="${2:-0}"
    local exit_signal="${3:-0}"
    local permanent_stop="${4:-true}"

    local exit_reason
    exit_reason=$(get_exit_reason "${exit_code}" "${exit_signal}")

    log_info "${service_name}: Service exited (${exit_reason})"

    # Check if clean exit (exit code 0 and no signal)
    if [ "${exit_code}" -eq 0 ] && [ "${exit_signal}" -eq 0 ]; then
        log_info "${service_name}: Clean exit, resetting restart counter"
        reset_restart_count "${service_name}"
        return 0
    fi

    # Check if service ran long enough to reset counter
    check_reset_counter "${service_name}"

    # Increment restart counter
    local restart_count
    restart_count=$(increment_restart_count "${service_name}")

    log_warning "${service_name}: Restart attempt #${restart_count} (${exit_reason})"

    # Check if exceeded max restart attempts
    if [ "${restart_count}" -ge "${MAX_RESTART_ATTEMPTS}" ]; then
        log_error "${service_name}: CRITICAL - Maximum restart attempts (${MAX_RESTART_ATTEMPTS}) reached!"

        send_ha_notification "${service_name}" \
            "Service has crashed ${restart_count} times. Last exit: ${exit_reason}. Manual intervention may be required."

        if [ "${permanent_stop}" = "true" ]; then
            log_error "${service_name}: Service will NOT restart. Manual intervention required."
            # Tell s6 to NOT restart this service
            exit 125
        else
            log_warning "${service_name}: Continuing to retry at max backoff (${BACKOFF_MAX_SECONDS}s)."
            sleep "${BACKOFF_MAX_SECONDS}"
            return 0
        fi
    fi

    # Calculate and apply backoff delay
    local backoff_delay
    backoff_delay=$(calculate_backoff "${restart_count}")

    log_warning "${service_name}: Applying backoff delay: ${backoff_delay} seconds (attempt ${restart_count}/${MAX_RESTART_ATTEMPTS})"

    # Send notification for repeated failures
    if [ "${restart_count}" -ge 3 ]; then
        send_ha_notification "${service_name}" \
            "Service has restarted ${restart_count} times. Current backoff: ${backoff_delay}s. Last exit: ${exit_reason}"
    fi

    # Sleep for backoff period
    sleep "${backoff_delay}"

    # Tell s6 to restart the service
    return 0
}

# Export functions for use in finish scripts
export -f log_info
export -f log_warning
export -f log_error
export -f send_ha_notification
export -f get_restart_count
export -f increment_restart_count
export -f reset_restart_count
export -f check_reset_counter
export -f calculate_backoff
export -f get_exit_reason
export -f handle_service_exit
