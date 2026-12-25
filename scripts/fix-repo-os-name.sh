#!/usr/bin/env bash

set -euo pipefail

readonly MARIADB_REPO_PATH="/etc/apt/sources.list.d/mariadb.list"
OSNAME=""
OSVER=""

check_os() {
    if [[ ! -r /etc/os-release ]]; then
        echo "Cannot identify OS: /etc/os-release is missing or unreadable." >&2
        return 1
    fi

    # /etc/os-release is shell-compatible and provided by the operating system.
    # shellcheck disable=SC1091
    . /etc/os-release

    case "${ID:-}" in
        centos)
            OSNAME=centos
            OSVER="${VERSION_ID%%.*}"
            case "$OSVER" in
                7|8|9|10) ;;
                *)
                    echo "Unsupported CentOS version: ${VERSION_ID:-unknown} (supported: 7-10)." >&2
                    return 1
                    ;;
            esac
            ;;
        ubuntu)
            OSNAME=ubuntu
            OSVER="${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}"
            case "${VERSION_ID%%.*}" in
                20|22|24|26) ;;
                *)
                    echo "Unsupported Ubuntu version: ${VERSION_ID:-unknown} (supported LTS releases: 20.04, 22.04, 24.04, 26.04)." >&2
                    return 1
                    ;;
            esac
            ;;
        debian)
            OSNAME=debian
            OSVER="${VERSION_CODENAME:-}"
            case "${VERSION_ID%%.*}" in
                9|10|11|12|13) ;;
                *)
                    echo "Unsupported Debian version: ${VERSION_ID:-unknown} (supported: 9-13)." >&2
                    return 1
                    ;;
            esac
            ;;
        *)
            echo "Unsupported OS: ${PRETTY_NAME:-${ID:-unknown}}" >&2
            return 1
            ;;
    esac

    if [[ "$OSNAME" != centos && -z "$OSVER" ]]; then
        echo "Cannot determine the ${OSNAME} release codename from /etc/os-release." >&2
        return 1
    fi
}

centos_update_repo_os() {
    echo 'No need to update APT repository for CentOS.'
}

debian_update_repo_os() {
    if [[ ! -f "$MARIADB_REPO_PATH" ]]; then
        echo "MariaDB repository file not found: $MARIADB_REPO_PATH" >&2
        return 1
    fi

    # Match supported Debian and Ubuntu codenames so unrelated repository
    # entries are left untouched. This includes the current stable releases.
    local supported_codenames='(focal|jammy|noble|resolute|stretch|buster|bullseye|bookworm|trixie)'
    local repo_os
    repo_os=$(awk -v supported="$supported_codenames" '
        /^[[:space:]]*#/ || NF < 4 { next }
        {
            candidate = $(NF - 1)
            if (candidate ~ supported) {
                print candidate
                exit
            }
        }
    ' "$MARIADB_REPO_PATH")

    if [[ -z "$repo_os" ]]; then
        echo "No supported Debian/Ubuntu codename found in $MARIADB_REPO_PATH" >&2
        return 1
    fi

    if [[ "$repo_os" == "$OSVER" ]]; then
        echo "MariaDB repository already uses $OSVER."
        return 0
    fi

    echo "Updating MariaDB repository codename: $repo_os -> $OSVER"
    awk -v old="$repo_os" -v new="$OSVER" '
        /^[[:space:]]*#/ || NF < 4 { print; next }
        $(NF - 1) == old { $(NF - 1) = new }
        { print }
    ' "$MARIADB_REPO_PATH" > "${MARIADB_REPO_PATH}.tmp"
    cat "${MARIADB_REPO_PATH}.tmp" > "$MARIADB_REPO_PATH"
    rm -f "${MARIADB_REPO_PATH}.tmp"
    echo 'Finished.'
}

main() {
    check_os
    case "$OSNAME" in
        centos) centos_update_repo_os ;;
        debian|ubuntu) debian_update_repo_os ;;
    esac
}

main "$@"
