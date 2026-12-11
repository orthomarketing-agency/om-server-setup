#!/usr/bin/env bash
set -euo pipefail

main() {
    if (( EUID != 0 )); then
        echo 'Run this setup as root.' >&2
        exit 1
    fi

    local private_ips private_ip
    private_ips=$(ip -4 -o addr show | awk '$3 == "inet" && $4 ~ /^10[.]77[.]/ {
        split($4, address, "/")
        print address[1]
    }')
    if [[ -z $private_ips ]]; then
        echo 'No local IPv4 address in 10.77.0.0/16 was found.' >&2
        exit 1
    fi
    private_ip=${private_ips%%$'\n'*}

    umask 077
    install -d -m 700 /opt/om-platform /opt/om-platform/backups
    cd /opt/om-platform

    # Serialize setup runs so a fresh installation generates its secrets only once.
    exec 9<.
    flock -x 9

    local temp_dir
    temp_dir=$(mktemp -d "$PWD/.setup-XXXXXXXX")
    # Expand temp_dir when the trap runs.
    # shellcheck disable=SC2064
    trap "rm -rf -- '$temp_dir'" EXIT

    if ! command -v docker >/dev/null 2>&1; then
        curl -fsSL https://get.docker.com -o "$temp_dir/get-docker.sh"
        bash "$temp_dir/get-docker.sh"
    fi

    if [[ ! -e .env ]]; then
        local postgres_password encryption_key
        postgres_password=$(openssl rand -hex 24)
        encryption_key=$(openssl rand -hex 32)
        printf 'POSTGRES_USER=n8n\nPOSTGRES_DB=n8n\nPOSTGRES_PASSWORD=%s\nN8N_ENCRYPTION_KEY=%s\nPRIV_IP=%s\n' \
            "$postgres_password" "$encryption_key" "$private_ip" > "$temp_dir/.env"
        mv -- "$temp_dir/.env" .env
    fi

    # Keep the stored binding on reruns and check that it is still assigned locally.
    private_ip=$(sed -n 's/^PRIV_IP=//p' .env)
    if [[ -z $private_ip || $private_ip == *$'\n'* ]] ||
        ! grep -Fxq -- "$private_ip" <<< "$private_ips"; then
        echo 'PRIV_IP in /opt/om-platform/.env must match a local IPv4 address in 10.77.0.0/16.' >&2
        exit 1
    fi

    curl -fsSL https://raw.githubusercontent.com/orthomarketing-agency/om-server-setup/main/docker-compose.yml \
        -o "$temp_dir/docker-compose.yml"
    mv -- "$temp_dir/docker-compose.yml" docker-compose.yml

    # Compose gives exported variables precedence over values in .env.
    unset POSTGRES_USER POSTGRES_DB POSTGRES_PASSWORD N8N_ENCRYPTION_KEY PRIV_IP
    docker compose --env-file .env -f docker-compose.yml pull
    docker compose --env-file .env -f docker-compose.yml up -d

    if [[ ! -x /usr/sbin/cron ]]; then
        apt-get update
        DEBIAN_FRONTEND=noninteractive apt-get install -y cron
    fi

    # Write a complete backup before publishing it under the dated filename.
    cat > "$temp_dir/om-platform-backup" <<'CRON'
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
15 3 * * * root set -euo pipefail; umask 077; cd /opt/om-platform; day=$(date +\%F); tmp=$(mktemp backups/.n8n-XXXXXXXX); trap 'rm -f -- "$tmp"' EXIT; docker compose --env-file .env -f docker-compose.yml exec -T postgres sh -c 'PGPASSWORD="$POSTGRES_PASSWORD" pg_dump --username="$POSTGRES_USER" --dbname="$POSTGRES_DB"' | gzip > "$tmp"; mv -f -- "$tmp" "backups/n8n-$day.sql.gz"; find backups -maxdepth 1 -type f -name 'n8n-????-??-??.sql.gz' -mmin +20159 -delete
CRON
    install -m 644 "$temp_dir/om-platform-backup" /etc/cron.d/om-platform-backup
    systemctl enable --now cron

    local n8n_url="http://$private_ip:5678"
    # The timeout subprocess receives the URL as its first argument.
    # shellcheck disable=SC2016
    if ! timeout 90s bash -c '
        until curl -fsS --noproxy "*" --max-time 2 -o /dev/null "$1/healthz" 2>/dev/null; do
            sleep 2
        done
    ' bash "$n8n_url"; then
        echo 'n8n did not answer /healthz within 90 seconds.' >&2
        exit 1
    fi

    printf 'Setup complete.\nn8n is reachable only on the private network at %s\n' "$n8n_url"
    echo '/opt/om-platform/.env holds the encryption key and must be backed up somewhere safe.'
}

# Keep the entry point last so a truncated download cannot start setup.
main "$@"
