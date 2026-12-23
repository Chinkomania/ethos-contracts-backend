#!/usr/bin/env bash
# scripts/test_backup_restore.sh
#
# Verifies that scripts/backup_contract_state.sh produces an encrypted backup
# that can be decrypted and restored, and that plaintext state is never left
# on disk.
#
# Usage:
#   ./scripts/test_backup_restore.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKUP_SCRIPT="${SCRIPT_DIR}/backup_contract_state.sh"

for cmd in age age-keygen jq sha256sum; do
  if ! command -v "$cmd" &>/dev/null; then
    echo "SKIP: required command not found: $cmd" >&2
    exit 0
  fi
done

TMP_DIR="$(mktemp -d)"
cleanup() {
  rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

mkdir -p "${TMP_DIR}/bin" "${TMP_DIR}/work"

# Stub the stellar CLI so the test runs without network access.
cat > "${TMP_DIR}/bin/stellar" <<'STUB'
#!/usr/bin/env bash
# Args: stellar --rpc-url <url> <ledger|contract> ...
case "${3:-}" in
  ledger)
    echo '{"sequence": 4242, "closed_at": "2026-12-23T00:00:00Z"}'
    ;;
  contract)
    echo '[{"key": "owner", "val": "GABC"}, {"key": "beneficiary", "val": "GDEF"}]'
    ;;
  *)
    echo "unexpected stellar invocation: $*" >&2
    exit 1
    ;;
esac
STUB
chmod +x "${TMP_DIR}/bin/stellar"

# Generate an ephemeral age key pair.
IDENTITY="${TMP_DIR}/identity.txt"
age-keygen -o "${IDENTITY}" 2>/dev/null
RECIPIENT="$(age-keygen -y "${IDENTITY}")"

OUTPUT_DIR="${TMP_DIR}/backups"
CONTRACT_ID="CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC"

PATH="${TMP_DIR}/bin:${PATH}" \
CONTRACT_TTL_VAULT="${CONTRACT_ID}" \
STELLAR_RPC_URL="https://example.invalid" \
BACKUP_AGE_RECIPIENT="${RECIPIENT}" \
BACKUP_AGE_IDENTITY="${IDENTITY}" \
  "${BACKUP_SCRIPT}" --network testnet --output-dir "${OUTPUT_DIR}" --keep 5 \
  > "${TMP_DIR}/backup.log" 2>&1 || {
    echo "FAIL: backup script exited non-zero" >&2
    cat "${TMP_DIR}/backup.log" >&2
    exit 1
  }

NETWORK_DIR="${OUTPUT_DIR}/testnet"
BACKUP_FILE="$(find "${NETWORK_DIR}" -maxdepth 1 -name 'state-*.json.age' -print -quit)"

if [[ -z "${BACKUP_FILE}" || ! -f "${BACKUP_FILE}" ]]; then
  echo "FAIL: no encrypted backup (state-*.json.age) was written." >&2
  exit 1
fi

if [[ -n "$(find "${NETWORK_DIR}" -maxdepth 1 -name 'state-*.json' -print -quit)" ]]; then
  echo "FAIL: plaintext backup JSON was left on disk." >&2
  exit 1
fi

if ! grep -q '^age-encryption.org/v1$' "${BACKUP_FILE}"; then
  echo "FAIL: backup file is not age-encrypted." >&2
  exit 1
fi

PERMS="$(stat -c '%a' "${BACKUP_FILE}" 2>/dev/null || stat -f '%Lp' "${BACKUP_FILE}")"
if [[ "${PERMS}" != "600" ]]; then
  echo "FAIL: backup permissions are ${PERMS}, expected 600." >&2
  exit 1
fi

DIR_PERMS="$(stat -c '%a' "${NETWORK_DIR}" 2>/dev/null || stat -f '%Lp' "${NETWORK_DIR}")"
if [[ "${DIR_PERMS}" != "700" ]]; then
  echo "FAIL: backup directory permissions are ${DIR_PERMS}, expected 700." >&2
  exit 1
fi

CHECKSUM_FILE="${BACKUP_FILE%.json.age}.sha256"
if [[ ! -f "${CHECKSUM_FILE}" ]]; then
  echo "FAIL: checksum file missing: ${CHECKSUM_FILE}" >&2
  exit 1
fi
if ! sha256sum --check "${CHECKSUM_FILE}" >/dev/null 2>&1; then
  echo "FAIL: checksum verification failed." >&2
  exit 1
fi

LATEST_LINK="${NETWORK_DIR}/latest.json.age"
if [[ ! -L "${LATEST_LINK}" ]]; then
  echo "FAIL: latest symlink missing: ${LATEST_LINK}" >&2
  exit 1
fi
if [[ "$(readlink "${LATEST_LINK}")" != "$(basename "${BACKUP_FILE}")" ]]; then
  echo "FAIL: latest symlink does not point to the new backup." >&2
  exit 1
fi

# Restore: decrypt the backup with the identity and validate the payload.
RESTORED="${TMP_DIR}/restored.json"
if ! age --decrypt --identity "${IDENTITY}" --output "${RESTORED}" "${BACKUP_FILE}"; then
  echo "FAIL: could not decrypt backup." >&2
  exit 1
fi

if ! jq -e \
  --arg contract "${CONTRACT_ID}" \
  '.schema_version == "1"
   and .network == "testnet"
   and .contract_id == $contract
   and .ledger_sequence == "4242"
   and (.exported_at | length > 0)
   and (.entries | length) == 2
   and .entries[0].key == "owner"
   and .entries[1].key == "beneficiary"' "${RESTORED}" >/dev/null; then
  echo "FAIL: restored payload does not match expected state." >&2
  cat "${RESTORED}" >&2
  exit 1
fi

# A corrupted backup must fail checksum verification when restoring.
CORRUPT_DIR="${TMP_DIR}/corrupt"
mkdir -p "${CORRUPT_DIR}"
cp "${BACKUP_FILE}" "${CORRUPT_DIR}/state.json.age"
printf 'x' >> "${CORRUPT_DIR}/state.json.age"
if age --decrypt --identity "${IDENTITY}" "${CORRUPT_DIR}/state.json.age" >/dev/null 2>&1; then
  echo "FAIL: tampered age file decrypted successfully." >&2
  exit 1
fi

echo "PASS: encrypted backup was written, restricted, verified, decrypted and restored."
