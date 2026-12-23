#!/usr/bin/env bash
# backup_contract_state.sh — Export and archive Ethos-Protocol contract state
#
# Usage:
#   ./scripts/backup_contract_state.sh [OPTIONS]
#
# Options:
#   --network <name>       Stellar network to query (default: testnet)
#   --output-dir <path>    Directory to write backups (default: ./backups)
#   --keep <n>             Number of versioned backups to retain (default: 30)
#   --recipient <key>      age recipient public key used to encrypt the backup
#   --verify               Verify the backup after writing (default: on)
#   --no-verify            Skip verification step
#   --dry-run              Print what would be exported without writing files
#
# Environment variables (override defaults):
#   CONTRACT_TTL_VAULT     Contract ID of the deployed vault contract
#   STELLAR_RPC_URL        Stellar RPC endpoint
#   BACKUP_OUTPUT_DIR      Default output directory
#   BACKUP_KEEP            Number of backups to retain
#   BACKUP_AGE_RECIPIENT   age recipient public key (required)
#   BACKUP_AGE_IDENTITY    Path to an age identity file used to verify that the
#                          encrypted backup can be decrypted (optional)
#
# Encryption:
#   Backups are encrypted with age (https://age-encryption.org) to the recipient
#   given by --recipient / BACKUP_AGE_RECIPIENT. The public key can be shared
#   with the backup host; only holders of the matching identity can restore.
#   Generate a key pair with:
#     age-keygen -o backup-identity.txt
#     age-keygen -y backup-identity.txt   # prints the age1... recipient
#
#   The plaintext payload is only ever written to a private temporary directory
#   (mode 0700) and removed immediately after encryption. The encrypted backup
#   is written with mode 0600 inside a mode 0700 backup directory.
#
# Examples:
#   # Daily backup to default dir
#   ./scripts/backup_contract_state.sh --network testnet \
#     --recipient age1ql3z7hjy54pw3hyww5ayyfg7zqgvc7w3j2elw8zmrj2kg5sfn9aqmcac8p
#
#   # Mainnet backup with 90-day retention
#   ./scripts/backup_contract_state.sh --network mainnet --keep 90 --output-dir /mnt/backups/ethos \
#     --recipient age1ql3z7hjy54pw3hyww5ayyfg7zqgvc7w3j2elw8zmrj2kg5sfn9aqmcac8p
#
#   # Dry run
#   ./scripts/backup_contract_state.sh --dry-run
#
# Exit codes:
#   0  Success
#   1  Missing dependency or configuration error
#   2  Export failure
#   3  Verification failure

set -euo pipefail
umask 077

# ── Defaults ──────────────────────────────────────────────────────────────────

NETWORK="${STELLAR_NETWORK:-testnet}"
OUTPUT_DIR="${BACKUP_OUTPUT_DIR:-./backups}"
KEEP="${BACKUP_KEEP:-30}"
RECIPIENT="${BACKUP_AGE_RECIPIENT:-}"
AGE_IDENTITY="${BACKUP_AGE_IDENTITY:-}"
VERIFY=true
DRY_RUN=false

# ── Argument parsing ───────────────────────────────────────────────────────────

while [[ $# -gt 0 ]]; do
  case "$1" in
    --network)    NETWORK="$2";     shift 2 ;;
    --output-dir) OUTPUT_DIR="$2";  shift 2 ;;
    --keep)       KEEP="$2";        shift 2 ;;
    --recipient)  RECIPIENT="$2";   shift 2 ;;
    --verify)     VERIFY=true;      shift   ;;
    --no-verify)  VERIFY=false;     shift   ;;
    --dry-run)    DRY_RUN=true;     shift   ;;
    *)
      echo "Unknown option: $1" >&2
      echo "Run with --help or read the header comments for usage." >&2
      exit 1
      ;;
  esac
done

# ── Dependency checks ─────────────────────────────────────────────────────────

for cmd in stellar jq sha256sum age; do
  if ! command -v "$cmd" &>/dev/null; then
    echo "ERROR: required command not found: $cmd" >&2
    exit 1
  fi
done

if [[ -z "$RECIPIENT" ]]; then
  echo "ERROR: BACKUP_AGE_RECIPIENT is not set." >&2
  echo "Provide an age recipient public key (age1...) via --recipient or BACKUP_AGE_RECIPIENT." >&2
  exit 1
fi

if [[ -n "$AGE_IDENTITY" && ! -f "$AGE_IDENTITY" ]]; then
  echo "ERROR: BACKUP_AGE_IDENTITY points to a missing file: $AGE_IDENTITY" >&2
  exit 1
fi

# ── Contract ID resolution ────────────────────────────────────────────────────

CONTRACT_ID="${CONTRACT_TTL_VAULT:-}"
if [[ -z "$CONTRACT_ID" ]]; then
  # Fall back to environments.toml
  if command -v grep &>/dev/null && [[ -f environments.toml ]]; then
    CONTRACT_ID=$(grep -A5 "^\[$NETWORK\]" environments.toml \
      | grep "contract_id" \
      | head -1 \
      | sed 's/.*=\s*"\(.*\)"/\1/')
  fi
fi

if [[ -z "$CONTRACT_ID" || "$CONTRACT_ID" == "<your-contract-id>" ]]; then
  echo "ERROR: CONTRACT_TTL_VAULT is not set and could not be resolved from environments.toml." >&2
  echo "Set the CONTRACT_TTL_VAULT environment variable or update environments.toml." >&2
  exit 1
fi

# ── RPC URL resolution ────────────────────────────────────────────────────────

case "$NETWORK" in
  mainnet)  DEFAULT_RPC="https://mainnet.sorobanrpc.com" ;;
  testnet)  DEFAULT_RPC="https://soroban-testnet.stellar.org" ;;
  futurenet) DEFAULT_RPC="https://rpc-futurenet.stellar.org" ;;
  standalone) DEFAULT_RPC="http://localhost:8000/soroban/rpc" ;;
  *)        DEFAULT_RPC="" ;;
esac
RPC_URL="${STELLAR_RPC_URL:-$DEFAULT_RPC}"

if [[ -z "$RPC_URL" ]]; then
  echo "ERROR: STELLAR_RPC_URL is not set for network '$NETWORK'." >&2
  exit 1
fi

# ── Timestamp & paths ─────────────────────────────────────────────────────────

TIMESTAMP=$(date -u +"%Y%m%dT%H%M%SZ")
BACKUP_DIR="$OUTPUT_DIR/$NETWORK"
BACKUP_FILE="$BACKUP_DIR/state-${TIMESTAMP}.json.age"
CHECKSUM_FILE="$BACKUP_DIR/state-${TIMESTAMP}.sha256"
LATEST_LINK="$BACKUP_DIR/latest.json.age"

TMP_DIR=""
cleanup() {
  if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then
    rm -rf "$TMP_DIR"
  fi
}
trap cleanup EXIT

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  Ethos-Protocol Contract State Backup"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  Network:     $NETWORK"
echo "  Contract:    $CONTRACT_ID"
echo "  RPC:         $RPC_URL"
echo "  Encryption:  age ($RECIPIENT)"
echo "  Output:      $BACKUP_FILE"
echo "  Retention:   $KEEP backups"
echo "  Dry run:     $DRY_RUN"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

if [[ "$DRY_RUN" == "true" ]]; then
  echo ""
  echo "[dry-run] Would create directory: $BACKUP_DIR"
  echo "[dry-run] Would export ledger entries for contract: $CONTRACT_ID"
  echo "[dry-run] Would encrypt payload with age to: $BACKUP_FILE"
  echo "[dry-run] Would write checksum to: $CHECKSUM_FILE"
  echo "[dry-run] Would update symlink:    $LATEST_LINK -> $(basename "$BACKUP_FILE")"
  echo "[dry-run] Would prune backups older than $KEEP versions."
  echo ""
  echo "Dry run complete. No files written."
  exit 0
fi

# ── Create output directory ───────────────────────────────────────────────────

mkdir -p -m 700 "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"

# Private scratch space for the plaintext payload; removed by the EXIT trap.
TMP_DIR=$(mktemp -d)
PLAINTEXT_FILE="$TMP_DIR/payload.json"

# ── Export contract ledger entries ────────────────────────────────────────────

echo ""
echo "▶ Exporting contract ledger entries..."

# Build a metadata envelope alongside the raw ledger entries
LEDGER_INFO=$(stellar --rpc-url "$RPC_URL" \
  ledger \
  latest 2>/dev/null || echo '{}')

LEDGER_SEQ=$(echo "$LEDGER_INFO" | jq -r '.sequence // "unknown"')
LEDGER_TS=$(echo "$LEDGER_INFO"  | jq -r '.closed_at // "unknown"')

# Export all contract data entries as a JSON array
RAW_ENTRIES=$(stellar --rpc-url "$RPC_URL" \
  contract read \
  --id "$CONTRACT_ID" \
  --output json 2>/dev/null || echo '[]')

# Wrap in a versioned envelope
jq -n \
  --arg schema_version "1" \
  --arg network        "$NETWORK" \
  --arg contract_id    "$CONTRACT_ID" \
  --arg rpc_url        "$RPC_URL" \
  --arg timestamp      "$TIMESTAMP" \
  --arg ledger_seq     "$LEDGER_SEQ" \
  --arg ledger_ts      "$LEDGER_TS" \
  --argjson entries    "$RAW_ENTRIES" \
  '{
    schema_version: $schema_version,
    network:        $network,
    contract_id:    $contract_id,
    rpc_url:        $rpc_url,
    exported_at:    $timestamp,
    ledger_sequence: $ledger_seq,
    ledger_closed_at: $ledger_ts,
    entries:        $entries
  }' > "$PLAINTEXT_FILE"

if ! jq empty "$PLAINTEXT_FILE" 2>/dev/null; then
  echo "ERROR: Exported payload is not valid JSON." >&2
  exit 2
fi

# 1. Required fields present in the plaintext payload
ENTRY_COUNT=$(jq '.entries | length' "$PLAINTEXT_FILE")
EXPORT_TS=$(jq -r '.exported_at' "$PLAINTEXT_FILE")
SCHEMA_VER=$(jq -r '.schema_version' "$PLAINTEXT_FILE")

if [[ "$SCHEMA_VER" != "1" ]]; then
  echo "ERROR: Unexpected schema_version in backup: $SCHEMA_VER" >&2
  exit 2
fi

# ── Encrypt backup ────────────────────────────────────────────────────────────

echo ""
echo "▶ Encrypting backup with age..."

if ! age --encrypt --recipient "$RECIPIENT" --output "$BACKUP_FILE" "$PLAINTEXT_FILE"; then
  rm -f "$BACKUP_FILE"
  echo "ERROR: age encryption failed." >&2
  exit 2
fi
chmod 600 "$BACKUP_FILE"

# Remove the plaintext payload as soon as the ciphertext exists.
rm -f "$PLAINTEXT_FILE"
echo "✓ Encrypted backup written: $BACKUP_FILE"

AGE_HEADER=""
if [[ -s "$BACKUP_FILE" ]]; then
  IFS= read -r AGE_HEADER < "$BACKUP_FILE" || true
fi
if [[ "$AGE_HEADER" != "age-encryption.org/v1" ]]; then
  echo "ERROR: Encrypted backup is missing or not an age file: $BACKUP_FILE" >&2
  exit 2
fi

# ── Checksum ──────────────────────────────────────────────────────────────────

sha256sum "$BACKUP_FILE" > "$CHECKSUM_FILE"
chmod 600 "$CHECKSUM_FILE"
echo "✓ Checksum written: $CHECKSUM_FILE"

# ── Symlink latest ────────────────────────────────────────────────────────────

ln -sf "$(basename "$BACKUP_FILE")" "$LATEST_LINK"
echo "✓ Latest symlink updated: $LATEST_LINK"

# ── Verification ──────────────────────────────────────────────────────────────

if [[ "$VERIFY" == "true" ]]; then
  echo ""
  echo "▶ Verifying backup..."

  # 1. Checksum integrity over the encrypted artifact
  if ! sha256sum --check "$CHECKSUM_FILE" --status; then
    echo "ERROR: Checksum verification failed for $BACKUP_FILE" >&2
    exit 3
  fi
  echo "✓ Checksum verified"

  # 2. Permissions are restricted
  PERMS=$(stat -c '%a' "$BACKUP_FILE" 2>/dev/null || stat -f '%Lp' "$BACKUP_FILE")
  if [[ "$PERMS" != "600" ]]; then
    echo "ERROR: Backup file permissions are $PERMS, expected 600: $BACKUP_FILE" >&2
    exit 3
  fi
  echo "✓ Permissions restricted (600)"

  # 3. Decrypt and validate the restored payload when an identity is available
  if [[ -n "$AGE_IDENTITY" ]]; then
    RESTORED_FILE="$TMP_DIR/restored.json"
    if ! age --decrypt --identity "$AGE_IDENTITY" --output "$RESTORED_FILE" "$BACKUP_FILE"; then
      echo "ERROR: Failed to decrypt backup for verification: $BACKUP_FILE" >&2
      exit 3
    fi
    if ! jq empty "$RESTORED_FILE" 2>/dev/null; then
      echo "ERROR: Decrypted backup is not valid JSON: $BACKUP_FILE" >&2
      exit 3
    fi
    echo "✓ Decryption succeeded and JSON structure is valid"

    RESTORED_COUNT=$(jq '.entries | length' "$RESTORED_FILE")
    RESTORED_TS=$(jq -r '.exported_at' "$RESTORED_FILE")
    RESTORED_SCHEMA=$(jq -r '.schema_version' "$RESTORED_FILE")

    if [[ "$RESTORED_SCHEMA" != "1" ]]; then
      echo "ERROR: Unexpected schema_version in backup: $RESTORED_SCHEMA" >&2
      exit 3
    fi
    if [[ "$RESTORED_COUNT" != "$ENTRY_COUNT" || "$RESTORED_TS" != "$EXPORT_TS" ]]; then
      echo "ERROR: Decrypted payload does not match exported metadata." >&2
      exit 3
    fi
    rm -f "$RESTORED_FILE"
  else
    echo "✓ Payload validated before encryption (set BACKUP_AGE_IDENTITY to verify decryption)"
  fi

  echo "✓ Schema version: $SCHEMA_VER"
  echo "✓ Exported at:    $EXPORT_TS"
  echo "✓ Ledger entries: $ENTRY_COUNT"
fi

# ── Retention pruning ─────────────────────────────────────────────────────────

echo ""
echo "▶ Pruning old backups (keeping $KEEP most recent)..."

# List backups by modification time, oldest first; delete beyond $KEEP
BACKUP_LIST=$(find "$BACKUP_DIR" -maxdepth 1 -name 'state-*.json.age' \
  | sort)
BACKUP_COUNT=$(echo "$BACKUP_LIST" | grep -c '.' || true)

if [[ "$BACKUP_COUNT" -gt "$KEEP" ]]; then
  DELETE_COUNT=$(( BACKUP_COUNT - KEEP ))
  TO_DELETE=$(echo "$BACKUP_LIST" | head -n "$DELETE_COUNT")
  while IFS= read -r OLD_BACKUP; do
    OLD_CHECKSUM="${OLD_BACKUP%.json.age}.sha256"
    rm -f "$OLD_BACKUP" "$OLD_CHECKSUM"
    echo "  Pruned: $(basename "$OLD_BACKUP")"
  done <<< "$TO_DELETE"
  echo "✓ Pruned $DELETE_COUNT old backup(s)"
else
  echo "✓ No pruning needed ($BACKUP_COUNT / $KEEP slots used)"
fi

# ── Summary ───────────────────────────────────────────────────────────────────

echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  Backup complete"
echo "  File:    $BACKUP_FILE"
echo "  Entries: $ENTRY_COUNT"
echo "  Network: $NETWORK @ ledger $LEDGER_SEQ"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
