#!/usr/bin/env bash
# =============================================================================
# pg_migration_verify.sh - With Missing Data Dump
# =============================================================================

set -uo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

# ─────────────────────────────────────────────────────────────────────────────
# DEFAULTS
# ─────────────────────────────────────────────────────────────────────────────
OLD_HOST=""
OLD_PORT="5432"
OLD_DB=""
OLD_USER="postgres"
OLD_PASS=""
OLD_SCHEMA="public"

NEW_HOST=""
NEW_PORT="5432"
NEW_DB=""
NEW_USER="postgres"
NEW_PASS=""
NEW_SCHEMA="public"

MIGRATION_CUTOFF=""
SPECIFIC_TABLES=""
SAMPLE_MODE="false"
SAMPLE_SIZE="1000"
VERBOSE="false"
OUTPUT_DIR="./migration_verify_$(date +%Y%m%d_%H%M%S)"
FORCE_TS_COL=""
DUMP_MISSING="true"       # always dump missing rows
DUMP_FORMAT="csv"         # csv | insert | both
MAX_DUMP_ROWS="100000"    # safety limit

REPORT_FILE=""
LOG_FILE=""
MISMATCH_DIR=""
DUMP_DIR=""

TOTAL=0
PASSED=0
FAILED=0
SKIPPED=0

# ─────────────────────────────────────────────────────────────────────────────
# USAGE
# ─────────────────────────────────────────────────────────────────────────────
usage() {
    cat <<EOF

Usage: $(basename "$0") [OPTIONS]

Old (Source) DB:
  --old-host        Old instance host           (required)
  --old-port        Old instance port           (default: 5432)
  --old-db          Old instance database       (required)
  --old-user        Old instance user           (default: postgres)
  --old-pass        Old instance password       (required)
  --old-schema      Old instance schema         (default: public)

New (Target) DB:
  --new-host        New instance host           (required)
  --new-port        New instance port           (default: 5432)
  --new-db          New instance database       (required)
  --new-user        New instance user           (default: postgres)
  --new-pass        New instance password       (required)
  --new-schema      New instance schema         (default: public)

Options:
  --cutoff          Migration cutoff timestamp  e.g. '2024-12-01 00:00:00'
  --ts-col          Force timestamp column name (case-sensitive)
  --tables          Comma-separated table list  (default: all)
  --sample          Use sample mode
  --sample-size     Sample size                 (default: 1000)
  --dump-format     csv | insert | both         (default: both)
  --max-dump-rows   Max rows to dump            (default: 100000)
  --verbose         Show detailed output
  --output-dir      Output directory
  --help

Examples:
  # Full verification with data dump
  $(basename "$0") \\
    --old-host old-db --old-db proddb --old-pass secret \\
    --new-host new-db --new-db proddb --new-pass secret \\
    --tables SysInfo_boot_id \\
    --ts-col UploadTimeUTC \\
    --dump-format both \\
    --verbose

  # After running, re-insert missing rows:
  #   psql -h new-db -U postgres -d proddb -f dumps/SysInfo_boot_id_missing.sql

EOF
    exit 0
}

# ─────────────────────────────────────────────────────────────────────────────
# PARSE ARGS
# ─────────────────────────────────────────────────────────────────────────────
parse_args() {
    [[ $# -eq 0 ]] && usage
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --old-host)      OLD_HOST="$2";          shift 2 ;;
            --old-port)      OLD_PORT="$2";          shift 2 ;;
            --old-db)        OLD_DB="$2";            shift 2 ;;
            --old-user)      OLD_USER="$2";          shift 2 ;;
            --old-pass)      OLD_PASS="$2";          shift 2 ;;
            --old-schema)    OLD_SCHEMA="$2";        shift 2 ;;
            --new-host)      NEW_HOST="$2";          shift 2 ;;
            --new-port)      NEW_PORT="$2";          shift 2 ;;
            --new-db)        NEW_DB="$2";            shift 2 ;;
            --new-user)      NEW_USER="$2";          shift 2 ;;
            --new-pass)      NEW_PASS="$2";          shift 2 ;;
            --new-schema)    NEW_SCHEMA="$2";        shift 2 ;;
            --cutoff)        MIGRATION_CUTOFF="$2";  shift 2 ;;
            --ts-col)        FORCE_TS_COL="$2";      shift 2 ;;
            --tables)        SPECIFIC_TABLES="$2";   shift 2 ;;
            --sample)        SAMPLE_MODE="true";     shift ;;
            --sample-size)   SAMPLE_SIZE="$2";       shift 2 ;;
            --dump-format)   DUMP_FORMAT="$2";       shift 2 ;;
            --max-dump-rows) MAX_DUMP_ROWS="$2";     shift 2 ;;
            --verbose)       VERBOSE="true";         shift ;;
            --output-dir)    OUTPUT_DIR="$2";        shift 2 ;;
            --help|-h)       usage ;;
            *) echo -e "${RED}Unknown option: $1${NC}"; usage ;;
        esac
    done
}

# ─────────────────────────────────────────────────────────────────────────────
# VALIDATE
# ─────────────────────────────────────────────────────────────────────────────
validate_args() {
    local err=0
    [[ -z "$OLD_HOST" ]] && { echo -e "${RED}ERROR: --old-host required${NC}"; err=1; }
    [[ -z "$OLD_DB"   ]] && { echo -e "${RED}ERROR: --old-db required${NC}";   err=1; }
    [[ -z "$OLD_PASS" ]] && { echo -e "${RED}ERROR: --old-pass required${NC}"; err=1; }
    [[ -z "$NEW_HOST" ]] && { echo -e "${RED}ERROR: --new-host required${NC}"; err=1; }
    [[ -z "$NEW_DB"   ]] && { echo -e "${RED}ERROR: --new-db required${NC}";   err=1; }
    [[ -z "$NEW_PASS" ]] && { echo -e "${RED}ERROR: --new-pass required${NC}"; err=1; }
    command -v psql &>/dev/null || {
        echo -e "${RED}ERROR: psql not found${NC}"; err=1
    }
    [[ "$DUMP_FORMAT" != "csv" && \
       "$DUMP_FORMAT" != "insert" && \
       "$DUMP_FORMAT" != "both" ]] && {
        echo -e "${RED}ERROR: --dump-format must be csv, insert, or both${NC}"; err=1
    }
    [[ $err -eq 1 ]] && exit 1
}

# ─────────────────────────────────────────────────────────────────────────────
# SETUP
# ─────────────────────────────────────────────────────────────────────────────
setup() {
    mkdir -p "$OUTPUT_DIR"
    REPORT_FILE="${OUTPUT_DIR}/report.txt"
    LOG_FILE="${OUTPUT_DIR}/debug.log"
    MISMATCH_DIR="${OUTPUT_DIR}/mismatches"
    DUMP_DIR="${OUTPUT_DIR}/dumps"
    mkdir -p "$MISMATCH_DIR" "$DUMP_DIR"
    > "$REPORT_FILE"
    > "$LOG_FILE"
}

# ─────────────────────────────────────────────────────────────────────────────
# HELPERS
# ─────────────────────────────────────────────────────────────────────────────
log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" >> "$LOG_FILE"
}

output() {
    echo -e "$1"
    echo -e "$1" | sed 's/\x1b\[[0-9;]*m//g' >> "$REPORT_FILE"
}

run_old() {
    local sql="$1"
    log "OLD SQL: $sql"
    local result
    result=$(PGPASSWORD="$OLD_PASS" psql \
        -h "$OLD_HOST" -p "$OLD_PORT" \
        -U "$OLD_USER" -d "$OLD_DB" \
        -X -q -t -A \
        -c "$sql" 2>>"$LOG_FILE")
    local rc=$?
    log "OLD RC=$rc RESULT: ${result:0:300}"
    echo "$result"
    return $rc
}

run_new() {
    local sql="$1"
    log "NEW SQL: $sql"
    local result
    result=$(PGPASSWORD="$NEW_PASS" psql \
        -h "$NEW_HOST" -p "$NEW_PORT" \
        -U "$NEW_USER" -d "$NEW_DB" \
        -X -q -t -A \
        -c "$sql" 2>>"$LOG_FILE")
    local rc=$?
    log "NEW RC=$rc RESULT: ${result:0:300}"
    echo "$result"
    return $rc
}

run_old_to_file() {
    local sql="$1" outfile="$2"
    log "OLD->FILE: $outfile | SQL: $sql"
    PGPASSWORD="$OLD_PASS" psql \
        -h "$OLD_HOST" -p "$OLD_PORT" \
        -U "$OLD_USER" -d "$OLD_DB" \
        -X -q -t -A \
        -c "$sql" > "$outfile" 2>>"$LOG_FILE"
}

run_new_to_file() {
    local sql="$1" outfile="$2"
    log "NEW->FILE: $outfile | SQL: $sql"
    PGPASSWORD="$NEW_PASS" psql \
        -h "$NEW_HOST" -p "$NEW_PORT" \
        -U "$NEW_USER" -d "$NEW_DB" \
        -X -q -t -A \
        -c "$sql" > "$outfile" 2>>"$LOG_FILE"
}

# ─────────────────────────────────────────────────────────────────────────────
# TEST CONNECTIONS
# ─────────────────────────────────────────────────────────────────────────────
test_connections() {
    output ""
    output "${BOLD}${BLUE}=== Testing Connections ===${NC}"

    local ver
    ver=$(run_old "SELECT version();" 2>/dev/null) || {
        output "${RED}FAILED to connect to OLD: ${OLD_HOST}:${OLD_PORT}/${OLD_DB}${NC}"
        output "${YELLOW}See: ${LOG_FILE}${NC}"
        exit 1
    }
    output "${GREEN}OLD OK${NC} -> ${OLD_USER}@${OLD_HOST}:${OLD_PORT}/${OLD_DB}"
    output "  $(echo "$ver" | head -1)"

    ver=$(run_new "SELECT version();" 2>/dev/null) || {
        output "${RED}FAILED to connect to NEW: ${NEW_HOST}:${NEW_PORT}/${NEW_DB}${NC}"
        output "${YELLOW}See: ${LOG_FILE}${NC}"
        exit 1
    }
    output "${GREEN}NEW OK${NC} -> ${NEW_USER}@${NEW_HOST}:${NEW_PORT}/${NEW_DB}"
    output "  $(echo "$ver" | head -1)"
}

# ─────────────────────────────────────────────────────────────────────────────
# GET TIMESTAMP COLUMN (case-insensitive, checks data_type)
# ─────────────────────────────────────────────────────────────────────────────
get_timestamp_column() {
    local table="$1"

    if [[ -n "$FORCE_TS_COL" ]]; then
        local exists
        exists=$(run_old "
            SELECT COUNT(*) FROM information_schema.columns
            WHERE table_schema = '${OLD_SCHEMA}'
              AND table_name   = '${table}'
              AND column_name  = '${FORCE_TS_COL}'
              AND data_type LIKE '%timestamp%';
        " | tr -d '[:space:]')
        if [[ "$exists" == "1" ]]; then
            echo "$FORCE_TS_COL"
            return
        fi
        log "WARN: forced ts-col '${FORCE_TS_COL}' not found as timestamp in $table"
    fi

    run_old "
        SELECT column_name FROM information_schema.columns
        WHERE table_schema = '${OLD_SCHEMA}'
          AND table_name   = '${table}'
          AND data_type LIKE '%timestamp%'
          AND LOWER(column_name) IN (
              'uploadtimeutc','uploadtime','upload_time',
              'upload_time_utc','created_at','createdat',
              'inserted_at','insert_time','timestamp',
              'created','create_time','datetime'
          )
        ORDER BY
            CASE LOWER(column_name)
                WHEN 'uploadtimeutc'   THEN 1
                WHEN 'uploadtime'      THEN 2
                WHEN 'upload_time'     THEN 3
                WHEN 'upload_time_utc' THEN 4
                WHEN 'created_at'      THEN 5
                WHEN 'createdat'       THEN 6
                WHEN 'inserted_at'     THEN 7
                WHEN 'insert_time'     THEN 8
                WHEN 'timestamp'       THEN 9
                WHEN 'created'         THEN 10
                WHEN 'create_time'     THEN 11
                WHEN 'datetime'        THEN 12
            END
        LIMIT 1;
    " | tr -d '[:space:]'
}

# ─────────────────────────────────────────────────────────────────────────────
# GET ALL TIMESTAMP COLUMNS
# ─────────────────────────────────────────────────────────────────────────────
get_all_timestamp_columns() {
    local table="$1"
    run_old "
        SELECT column_name || ' (' || data_type || ')'
        FROM information_schema.columns
        WHERE table_schema = '${OLD_SCHEMA}'
          AND table_name   = '${table}'
          AND data_type LIKE '%timestamp%'
        ORDER BY ordinal_position;
    "
}

# ─────────────────────────────────────────────────────────────────────────────
# GET COLUMNS - ordered by ordinal_position for consistent output
# ─────────────────────────────────────────────────────────────────────────────
get_old_columns_ordered() {
    local table="$1"
    run_old "
        SELECT column_name
        FROM information_schema.columns
        WHERE table_schema = '${OLD_SCHEMA}'
          AND table_name   = '${table}'
        ORDER BY ordinal_position;
    "
}

get_common_columns() {
    local table="$1"
    local old_cols new_cols

    old_cols=$(run_old "
        SELECT column_name FROM information_schema.columns
        WHERE table_schema = '${OLD_SCHEMA}'
          AND table_name   = '${table}'
        ORDER BY column_name;
    ")
    new_cols=$(run_new "
        SELECT column_name FROM information_schema.columns
        WHERE table_schema = '${NEW_SCHEMA}'
          AND table_name   = '${table}'
        ORDER BY column_name;
    ")

    comm -12 \
        <(echo "$old_cols" | sort | grep -v '^$') \
        <(echo "$new_cols" | sort | grep -v '^$')
}

# ─────────────────────────────────────────────────────────────────────────────
# FIND UNIQUE COLUMN
# ─────────────────────────────────────────────────────────────────────────────
find_unique_column() {
    local table="$1"
    run_old "
        SELECT column_name FROM information_schema.columns
        WHERE table_schema = '${OLD_SCHEMA}'
          AND table_name   = '${table}'
          AND LOWER(column_name) IN (
              'id','uniquenum','unique_num','bootid','boot_id',
              'uniqueid','unique_id','uuid','guid',
              'serialnumber','serial_number'
          )
        ORDER BY
            CASE LOWER(column_name)
                WHEN 'id'            THEN 1
                WHEN 'uniquenum'     THEN 2
                WHEN 'unique_num'    THEN 3
                WHEN 'bootid'        THEN 4
                WHEN 'boot_id'       THEN 5
                WHEN 'uniqueid'      THEN 6
                WHEN 'unique_id'     THEN 7
                WHEN 'uuid'          THEN 8
                WHEN 'guid'          THEN 9
                WHEN 'serialnumber'  THEN 10
                WHEN 'serial_number' THEN 11
            END
        LIMIT 1;
    " | tr -d '[:space:]'
}

# ─────────────────────────────────────────────────────────────────────────────
# BUILD CHUNKED CHECKSUM SQL (30 cols per chunk)
# ─────────────────────────────────────────────────────────────────────────────
build_chunked_checksum_sql() {
    local table="$1" schema="$2" cols_newline="$3"
    local where_clause="$4" limit_clause="$5"

    local col_array=()
    while IFS= read -r col; do
        col=$(echo "$col" | tr -d '[:space:]')
        [[ -z "$col" ]] && continue
        col_array+=("$col")
    done <<< "$cols_newline"

    local total_cols=${#col_array[@]}
    local chunk_size=30
    local chunk_selects=""
    local i=0

    while [[ $i -lt $total_cols ]]; do
        local chunk_cols=""
        local j=0
        while [[ $j -lt $chunk_size && $((i + j)) -lt $total_cols ]]; do
            local col="${col_array[$((i + j))]}"
            if [[ -z "$chunk_cols" ]]; then
                chunk_cols="COALESCE(CAST(\"${col}\" AS TEXT),'')"
            else
                chunk_cols="${chunk_cols}, COALESCE(CAST(\"${col}\" AS TEXT),'')"
            fi
            j=$((j + 1))
        done
        if [[ -n "$chunk_selects" ]]; then
            chunk_selects="${chunk_selects} || "
        fi
        chunk_selects="${chunk_selects}MD5(CONCAT_WS('||', ${chunk_cols}))"
        i=$((i + chunk_size))
    done

    echo "
        SELECT COALESCE(
            MD5(STRING_AGG(row_hash, '|' ORDER BY row_hash)),
            'empty_table'
        ) AS checksum
        FROM (
            SELECT MD5(${chunk_selects}) AS row_hash
            FROM \"${schema}\".\"${table}\"
            ${where_clause}
            ${limit_clause}
        ) t;
    "
}

# ─────────────────────────────────────────────────────────────────────────────
# DUMP MISSING ROWS AS CSV
# ─────────────────────────────────────────────────────────────────────────────
dump_missing_csv() {
    local table="$1"
    local missing_ids_file="$2"   # file with one ID per line
    local unique_col="$3"
    local where_old="$4"
    local all_cols_ordered="$5"   # newline-separated column list

    local csv_file="${DUMP_DIR}/${table}_missing.csv"

    output "  Dumping missing rows to CSV..."
    output "  File: ${CYAN}${csv_file}${NC}"

    # Build column select list in original order
    local col_select=""
    while IFS= read -r col; do
        col=$(echo "$col" | tr -d '[:space:]')
        [[ -z "$col" ]] && continue
        if [[ -z "$col_select" ]]; then
            col_select="\"${col}\""
        else
            col_select="${col_select}, \"${col}\""
        fi
    done <<< "$all_cols_ordered"

    # Build IN clause from missing IDs file
    # Use a temp table approach via COPY for large sets
    local missing_count
    missing_count=$(wc -l < "$missing_ids_file" | tr -d '[:space:]')

    output "  Fetching ${missing_count} missing rows from OLD..."

    # Write CSV header first
    PGPASSWORD="$OLD_PASS" psql \
        -h "$OLD_HOST" -p "$OLD_PORT" \
        -U "$OLD_USER" -d "$OLD_DB" \
        -X -q \
        --csv \
        -c "
            SELECT ${col_select}
            FROM \"${OLD_SCHEMA}\".\"${table}\"
            ${where_old}
            AND CAST(\"${unique_col}\" AS TEXT) = ANY(
                ARRAY[$(awk '{printf "\x27%s\x27,", $0}' "$missing_ids_file" | sed 's/,$//')]
            )
            ORDER BY \"${unique_col}\"
            LIMIT ${MAX_DUMP_ROWS};
        " > "$csv_file" 2>>"$LOG_FILE"

    local rc=$?
    if [[ $rc -eq 0 && -s "$csv_file" ]]; then
        local row_count
        row_count=$(( $(wc -l < "$csv_file") - 1 ))  # subtract header
        output "  ${GREEN}CSV dump complete: ${row_count} rows -> ${csv_file}${NC}"
    else
        output "  ${YELLOW}CSV dump may have issues, check: ${LOG_FILE}${NC}"
        # Fallback: use COPY command
        dump_missing_csv_copy "$table" "$missing_ids_file" "$unique_col" \
                              "$where_old" "$col_select" "$csv_file"
    fi
}

# Fallback CSV using COPY (handles large datasets better)
dump_missing_csv_copy() {
    local table="$1" missing_ids_file="$2" unique_col="$3"
    local where_old="$4" col_select="$5" csv_file="$6"

    output "  Trying COPY method for CSV..."

    # Create temp file with the COPY command
    local copy_sql="${MISMATCH_DIR}/${table}_copy.sql"
    cat > "$copy_sql" <<ENDSQL
\COPY (
    SELECT ${col_select}
    FROM "${OLD_SCHEMA}"."${table}"
    ${where_old}
    AND CAST("${unique_col}" AS TEXT) = ANY(
        ARRAY[$(awk '{printf "\x27%s\x27,", $0}' "$missing_ids_file" | sed 's/,$//')]
    )
    ORDER BY "${unique_col}"
    LIMIT ${MAX_DUMP_ROWS}
) TO '${csv_file}' WITH CSV HEADER DELIMITER ',';
ENDSQL

    PGPASSWORD="$OLD_PASS" psql \
        -h "$OLD_HOST" -p "$OLD_PORT" \
        -U "$OLD_USER" -d "$OLD_DB" \
        -X -q \
        -f "$copy_sql" 2>>"$LOG_FILE"

    if [[ -s "$csv_file" ]]; then
        local row_count
        row_count=$(( $(wc -l < "$csv_file") - 1 ))
        output "  ${GREEN}CSV dump complete: ${row_count} rows -> ${csv_file}${NC}"
    else
        output "  ${RED}CSV dump failed. Check: ${LOG_FILE}${NC}"
    fi
}

# ─────────────────────────────────────────────────────────────────────────────
# DUMP MISSING ROWS AS INSERT SQL
# ─────────────────────────────────────────────────────────────────────────────
dump_missing_insert_sql() {
    local table="$1"
    local missing_ids_file="$2"
    local unique_col="$3"
    local where_old="$4"
    local all_cols_ordered="$5"

    local sql_file="${DUMP_DIR}/${table}_missing.sql"
    local missing_count
    missing_count=$(wc -l < "$missing_ids_file" | tr -d '[:space:]')

    output "  Generating INSERT SQL for ${missing_count} missing rows..."
    output "  File: ${CYAN}${sql_file}${NC}"

    # Build column list
    local col_list="" col_select=""
    while IFS= read -r col; do
        col=$(echo "$col" | tr -d '[:space:]')
        [[ -z "$col" ]] && continue
        if [[ -z "$col_list" ]]; then
            col_list="\"${col}\""
            col_select="\"${col}\""
        else
            col_list="${col_list}, \"${col}\""
            col_select="${col_select}, \"${col}\""
        fi
    done <<< "$all_cols_ordered"

    # Write SQL file header
    cat > "$sql_file" <<ENDSQL
-- ============================================================
-- Missing rows from OLD instance: ${OLD_HOST}/${OLD_DB}
-- Table: ${OLD_SCHEMA}.${table}
-- Generated: $(date '+%Y-%m-%d %H:%M:%S')
-- Missing row count: ${missing_count}
-- Unique column used: ${unique_col}
-- ============================================================
-- To apply: psql -h NEW_HOST -U postgres -d NEW_DB -f $(basename "$sql_file")
-- ============================================================

BEGIN;

ENDSQL

    # Fetch missing rows and generate INSERT statements
    # Use psql with custom format to build INSERT values
    local tmp_data="${MISMATCH_DIR}/${table}_raw_data.tmp"

    # Get data as CSV first, then convert to INSERT
    PGPASSWORD="$OLD_PASS" psql \
        -h "$OLD_HOST" -p "$OLD_PORT" \
        -U "$OLD_USER" -d "$OLD_DB" \
        -X -q \
        --csv \
        -c "
            SELECT ${col_select}
            FROM \"${OLD_SCHEMA}\".\"${table}\"
            ${where_old}
            AND CAST(\"${unique_col}\" AS TEXT) = ANY(
                ARRAY[$(awk '{printf "\x27%s\x27,", $0}' "$missing_ids_file" | sed 's/,$//')]
            )
            ORDER BY \"${unique_col}\"
            LIMIT ${MAX_DUMP_ROWS};
        " > "$tmp_data" 2>>"$LOG_FILE"

    if [[ ! -s "$tmp_data" ]]; then
        output "  ${RED}Failed to fetch data for INSERT generation${NC}"
        return
    fi

    # Convert CSV to INSERT statements using Python (handles quoting/escaping)
    if command -v python3 &>/dev/null; then
        python3 - "$tmp_data" "$sql_file" "$table" "$NEW_SCHEMA" "$col_list" <<'PYEOF'
import sys
import csv
import os

csv_file   = sys.argv[1]
sql_file   = sys.argv[2]
table      = sys.argv[3]
schema     = sys.argv[4]
col_list   = sys.argv[5]

def pg_escape(val):
    """Escape a value for PostgreSQL INSERT."""
    if val == '' or val is None:
        return 'NULL'
    # Try integer
    try:
        int(val)
        return val
    except ValueError:
        pass
    # Try float
    try:
        float(val)
        return val
    except ValueError:
        pass
    # Boolean
    if val.lower() in ('true', 'false', 't', 'f'):
        return val.upper()
    # String - escape single quotes
    escaped = val.replace("'", "''")
    return f"'{escaped}'"

row_count = 0
with open(csv_file, 'r', encoding='utf-8', errors='replace') as f_in, \
     open(sql_file, 'a', encoding='utf-8') as f_out:

    reader = csv.reader(f_in)
    headers = next(reader)  # skip header row

    for row in reader:
        values = ', '.join(pg_escape(v) for v in row)
        f_out.write(
            f'INSERT INTO "{schema}"."{table}" ({col_list})\n'
            f'  VALUES ({values})\n'
            f'  ON CONFLICT DO NOTHING;\n'
        )
        row_count += 1

        # Progress every 10000 rows
        if row_count % 10000 == 0:
            print(f"  Generated {row_count} INSERT statements...")

with open(sql_file, 'a') as f_out:
    f_out.write(f'\nCOMMIT;\n')
    f_out.write(f'-- Total rows: {row_count}\n')

print(f"Done: {row_count} INSERT statements written")
PYEOF
        output "  ${GREEN}INSERT SQL complete -> ${sql_file}${NC}"
    else
        # Fallback: use pg_dump for specific rows
        output "  ${YELLOW}python3 not found, using pg_dump fallback...${NC}"
        dump_missing_pgdump "$table" "$missing_ids_file" "$unique_col" \
                            "$where_old" "$sql_file"
    fi

    rm -f "$tmp_data"
}

# ─────────────────────────────────────────────────────────────────────────────
# FALLBACK: pg_dump for missing rows
# ─────────────────────────────────────────────────────────────────────────────
dump_missing_pgdump() {
    local table="$1" missing_ids_file="$2" unique_col="$3"
    local where_old="$4" sql_file="$5"

    output "  Using pg_dump with --where filter..."

    local id_list
    id_list=$(awk '{printf "\x27%s\x27,", $0}' "$missing_ids_file" | sed 's/,$//')

    local where_dump="CAST(\"${unique_col}\" AS TEXT) IN (${id_list})"
    if [[ -n "$where_old" ]]; then
        # Combine with existing where
        local existing_cond="${where_old#WHERE }"
        where_dump="${existing_cond} AND ${where_dump}"
    fi

    PGPASSWORD="$OLD_PASS" pg_dump \
        -h "$OLD_HOST" -p "$OLD_PORT" \
        -U "$OLD_USER" -d "$OLD_DB" \
        --schema="$OLD_SCHEMA" \
        --table="$table" \
        --data-only \
        --column-inserts \
        --rows-per-insert=100 \
        --where="$where_dump" \
        -f "$sql_file" 2>>"$LOG_FILE"

    if [[ -s "$sql_file" ]]; then
        output "  ${GREEN}pg_dump complete -> ${sql_file}${NC}"
    else
        output "  ${RED}pg_dump failed. Check: ${LOG_FILE}${NC}"
    fi
}

# ─────────────────────────────────────────────────────────────────────────────
# FIND AND DUMP MISSING ROWS - main function
# ─────────────────────────────────────────────────────────────────────────────
find_and_dump_missing() {
    local table="$1"
    local unique_col="$2"
    local where_old="$3"
    local where_new="$4"
    local all_cols_ordered="$5"

    output ""
    output "  ${BOLD}${CYAN}[Missing Row Analysis - column: ${unique_col}]${NC}"

    local old_ids_file="${MISMATCH_DIR}/${table}_old_ids.tmp"
    local new_ids_file="${MISMATCH_DIR}/${table}_new_ids.tmp"
    local missing_file="${MISMATCH_DIR}/${table}_missing_ids.txt"
    local extra_file="${MISMATCH_DIR}/${table}_extra_in_new_ids.txt"

    # ── Fetch IDs ──────────────────────────────────────────────────────────
    output "  Fetching IDs from OLD instance..."
    run_old_to_file "
        SELECT CAST(\"${unique_col}\" AS TEXT)
        FROM \"${OLD_SCHEMA}\".\"${table}\"
        ${where_old}
        ORDER BY 1;
    " "$old_ids_file"

    output "  Fetching IDs from NEW instance (within cutoff)..."
    run_new_to_file "
        SELECT CAST(\"${unique_col}\" AS TEXT)
        FROM \"${NEW_SCHEMA}\".\"${table}\"
        ${where_new}
        ORDER BY 1;
    " "$new_ids_file"

    # Clean and sort
    grep -v '^$' "$old_ids_file" | sort -u > "${old_ids_file}.sorted"
    grep -v '^$' "$new_ids_file" | sort -u > "${new_ids_file}.sorted"

    local old_id_count new_id_count
    old_id_count=$(wc -l < "${old_ids_file}.sorted" | tr -d '[:space:]')
    new_id_count=$(wc -l < "${new_ids_file}.sorted" | tr -d '[:space:]')

    output "  OLD unique IDs : ${BOLD}${old_id_count}${NC}"
    output "  NEW unique IDs : ${BOLD}${new_id_count}${NC}"

    # ── Find missing ───────────────────────────────────────────────────────
    comm -23 "${old_ids_file}.sorted" "${new_ids_file}.sorted" \
        | grep -v '^$' > "$missing_file" || true

    comm -13 "${old_ids_file}.sorted" "${new_ids_file}.sorted" \
        | grep -v '^$' > "$extra_file" || true

    local missing_count extra_count
    missing_count=$(wc -l < "$missing_file" | tr -d '[:space:]')
    extra_count=$(wc -l < "$extra_file" | tr -d '[:space:]')

    output ""
    output "  ${BOLD}Results:${NC}"
    output "  Missing in NEW (need to restore) : ${RED}${missing_count}${NC}"
    output "  Extra in NEW within cutoff       : ${YELLOW}${extra_count}${NC}"

    # ── Preview missing IDs ────────────────────────────────────────────────
    if [[ "$missing_count" -gt 0 ]]; then
        output ""
        output "  ${YELLOW}First 20 missing '${unique_col}' values:${NC}"
        head -20 "$missing_file" | while IFS= read -r val; do
            [[ -z "$val" ]] && continue
            output "    ${RED}- ${val}${NC}"
        done
        [[ "$missing_count" -gt 20 ]] && \
            output "    ${YELLOW}... and $((missing_count - 20)) more (see: ${missing_file})${NC}"

        # ── Dump missing rows ──────────────────────────────────────────────
        output ""
        output "  ${BOLD}[Dumping Missing Rows]${NC}"

        if [[ "$DUMP_FORMAT" == "csv" || "$DUMP_FORMAT" == "both" ]]; then
            dump_missing_csv \
                "$table" "$missing_file" "$unique_col" \
                "$where_old" "$all_cols_ordered"
        fi

        if [[ "$DUMP_FORMAT" == "insert" || "$DUMP_FORMAT" == "both" ]]; then
            dump_missing_insert_sql \
                "$table" "$missing_file" "$unique_col" \
                "$where_old" "$all_cols_ordered"
        fi

        # ── Show sample of actual missing data ─────────────────────────────
        output ""
        output "  ${BOLD}[Sample of Missing Data - first 5 rows]${NC}"
        show_missing_data_preview "$table" "$missing_file" "$unique_col" "$where_old"

    else
        output "  ${GREEN}No missing rows found ${NC}"
    fi

    if [[ "$extra_count" -gt 0 ]]; then
        output ""
        output "  ${YELLOW}Extra IDs in NEW within cutoff (possible duplicates):${NC}"
        head -10 "$extra_file" | while IFS= read -r val; do
            [[ -z "$val" ]] && continue
            output "    ${YELLOW}+ ${val}${NC}"
        done
        output "  ${YELLOW}Full list: ${extra_file}${NC}"
    fi

    # Cleanup temp files
    rm -f "$old_ids_file" "$new_ids_file" \
          "${old_ids_file}.sorted" "${new_ids_file}.sorted"

    # Return missing count for caller
    echo "$missing_count"
}

# ─────────────────────────────────────────────────────────────────────────────
# SHOW PREVIEW OF MISSING DATA (formatted table)
# ─────────────────────────────────────────────────────────────────────────────
show_missing_data_preview() {
    local table="$1"
    local missing_ids_file="$2"
    local unique_col="$3"
    local where_old="$4"

    # Get first 5 missing IDs
    local preview_ids
    preview_ids=$(head -5 "$missing_ids_file" | \
        awk '{printf "\x27%s\x27,", $0}' | sed 's/,$//')

    if [[ -z "$preview_ids" ]]; then
        return
    fi

    local existing_cond=""
    if [[ -n "$where_old" ]]; then
        existing_cond="${where_old} AND"
    else
        existing_cond="WHERE"
    fi

    # Show as formatted psql output
    output "  ${CYAN}--- Preview of missing rows (from OLD instance) ---${NC}"
    PGPASSWORD="$OLD_PASS" psql \
        -h "$OLD_HOST" -p "$OLD_PORT" \
        -U "$OLD_USER" -d "$OLD_DB" \
        -X -q \
        -P "border=2" \
        -P "format=wrapped" \
        -P "columns=120" \
        -c "
            SELECT *
            FROM \"${OLD_SCHEMA}\".\"${table}\"
            ${existing_cond} CAST(\"${unique_col}\" AS TEXT) IN (${preview_ids})
            ORDER BY \"${unique_col}\";
        " 2>>"$LOG_FILE" | head -60 | while IFS= read -r line; do
            output "  $line"
        done
}

# ─────────────────────────────────────────────────────────────────────────────
# SHOW COLUMN DETAILS
# ─────────────────────────────────────────────────────────────────────────────
show_column_details() {
    local table="$1"

    output ""
    output "  ${BOLD}[Column Details]${NC}"
    output "  $(printf '%-35s %-28s %-10s %-15s' 'COLUMN' 'TYPE' 'NULLABLE' 'STATUS')"
    output "  $(printf '%0.s-' {1..90})"

    local old_col_data new_col_data
    old_col_data=$(run_old "
        SELECT column_name || '|' || data_type || '|' || is_nullable
        FROM information_schema.columns
        WHERE table_schema = '${OLD_SCHEMA}'
          AND table_name   = '${table}'
        ORDER BY ordinal_position;
    ")
    new_col_data=$(run_new "
        SELECT column_name || '|' || data_type || '|' || is_nullable
        FROM information_schema.columns
        WHERE table_schema = '${NEW_SCHEMA}'
          AND table_name   = '${table}'
        ORDER BY ordinal_position;
    ")

    while IFS='|' read -r col_name data_type is_nullable; do
        [[ -z "$col_name" ]] && continue
        local in_new status
        in_new=$(echo "$new_col_data" | grep "^${col_name}|" || true)
        if [[ -z "$in_new" ]]; then
            status="${RED}MISSING IN NEW${NC}"
        else
            local new_type
            new_type=$(echo "$in_new" | cut -d'|' -f2)
            [[ "$data_type" != "$new_type" ]] && \
                status="${YELLOW}TYPE DIFF: ${new_type}${NC}" || \
                status="${GREEN}OK${NC}"
        fi
        output "  $(printf '%-35s %-28s %-10s' \
            "${col_name:0:34}" "${data_type:0:27}" "${is_nullable:0:9}") ${status}"
    done <<< "$old_col_data"
}

# ─────────────────────────────────────────────────────────────────────────────
# COMPARE ONE TABLE
# ─────────────────────────────────────────────────────────────────────────────
compare_table() {
    local table="$1"
    local table_result="PASS"

    TOTAL=$((TOTAL + 1))

    output ""
    output "${BOLD}${BLUE}$(printf '=%.0s' {1..70})${NC}"
    output "${BOLD}  TABLE: ${CYAN}${table}${NC}"
    output "${BOLD}${BLUE}$(printf '=%.0s' {1..70})${NC}"
    log "START: $table"

    # ── Existence check ────────────────────────────────────────────────────
    local old_exists new_exists
    old_exists=$(run_old "
        SELECT COUNT(*) FROM information_schema.tables
        WHERE table_schema='${OLD_SCHEMA}' AND table_name='${table}';
    " | tr -d '[:space:]')
    new_exists=$(run_new "
        SELECT COUNT(*) FROM information_schema.tables
        WHERE table_schema='${NEW_SCHEMA}' AND table_name='${table}';
    " | tr -d '[:space:]')

    if [[ "$old_exists" != "1" ]]; then
        output "  ${YELLOW}Table not found in OLD - skipping${NC}"
        SKIPPED=$((SKIPPED + 1)); return
    fi
    if [[ "$new_exists" != "1" ]]; then
        output "  ${RED}Table NOT FOUND in NEW ❌${NC}"
        FAILED=$((FAILED + 1)); return
    fi

    # ── Description ────────────────────────────────────────────────────────
    output ""
    output "  ${BOLD}[Description]${NC}"
    local old_desc new_desc
    old_desc=$(run_old "
        SELECT COALESCE(obj_description(
            (quote_ident('${OLD_SCHEMA}')||'.'||quote_ident('${table}'))::regclass,
            'pg_class'), 'No description');
    ")
    new_desc=$(run_new "
        SELECT COALESCE(obj_description(
            (quote_ident('${NEW_SCHEMA}')||'.'||quote_ident('${table}'))::regclass,
            'pg_class'), 'No description');
    ")
    output "  OLD: ${old_desc}"
    output "  NEW: ${new_desc}"

    # ── Column details ─────────────────────────────────────────────────────
    if [[ "$VERBOSE" == "true" ]]; then
        show_column_details "$table"
    fi

    # ── Timestamp column detection ─────────────────────────────────────────
    output ""
    output "  ${BOLD}[Timestamp Column Detection]${NC}"

    local all_ts_cols
    all_ts_cols=$(get_all_timestamp_columns "$table")
    if [[ -n "$all_ts_cols" ]]; then
        output "  All timestamp columns:"
        while IFS= read -r ts_info; do
            [[ -z "$ts_info" ]] && continue
            output "    - ${ts_info}"
        done <<< "$all_ts_cols"
    else
        output "  ${YELLOW}No timestamp columns found${NC}"
    fi

    local ts_col
    ts_col=$(get_timestamp_column "$table")

    local where_old="" where_new=""
    local effective_cutoff="$MIGRATION_CUTOFF"

    if [[ -n "$ts_col" ]]; then
        output "  Using: ${CYAN}${ts_col}${NC}"

        if [[ -z "$effective_cutoff" ]]; then
            effective_cutoff=$(run_old "
                SELECT TO_CHAR(MAX(\"${ts_col}\"), 'YYYY-MM-DD HH24:MI:SS.US')
                FROM \"${OLD_SCHEMA}\".\"${table}\";
            " | tr -d '[:space:]')
            output "  Auto-cutoff: ${CYAN}${effective_cutoff}${NC} (MAX from OLD)"
        else
            output "  Manual cutoff: ${CYAN}${effective_cutoff}${NC}"
        fi

        if [[ -n "$effective_cutoff" ]]; then
            where_old="WHERE \"${ts_col}\" <= '${effective_cutoff}'"
            where_new="WHERE \"${ts_col}\" <= '${effective_cutoff}'"
        fi
    else
        output "  ${YELLOW}No timestamp column detected${NC}"
        output "  ${YELLOW}Hint: use --ts-col <ColumnName> to specify manually${NC}"
        output "  ${YELLOW}Comparing ALL rows${NC}"
    fi

    # ── Row counts ─────────────────────────────────────────────────────────
    output ""
    output "  ${BOLD}[Row Count]${NC}"

    local old_count new_count_filtered new_count_total
    old_count=$(run_old "
        SELECT COUNT(*) FROM \"${OLD_SCHEMA}\".\"${table}\" ${where_old};
    " | tr -d '[:space:]')
    new_count_filtered=$(run_new "
        SELECT COUNT(*) FROM \"${NEW_SCHEMA}\".\"${table}\" ${where_new};
    " | tr -d '[:space:]')
    new_count_total=$(run_new "
        SELECT COUNT(*) FROM \"${NEW_SCHEMA}\".\"${table}\";
    " | tr -d '[:space:]')

    local post_migration_rows
    post_migration_rows=$((new_count_total - new_count_filtered))

    output "  OLD rows (all)              : ${BOLD}${old_count}${NC}"
    output "  NEW rows (within cutoff)    : ${BOLD}${new_count_filtered}${NC}"
    output "  NEW rows (total)            : ${BOLD}${new_count_total}${NC}"
    output "  NEW rows added post-migrate : ${CYAN}${post_migration_rows}${NC}"

    if [[ "$old_count" == "$new_count_filtered" ]]; then
        output "  Status : ${GREEN}MATCH ${NC}"
    else
        local diff=$((old_count - new_count_filtered))
        output "  Status : ${RED}MISMATCH - ${diff} rows difference ${NC}"
        table_result="FAIL"
    fi

    # ── Unique column ──────────────────────────────────────────────────────
    output ""
    output "  ${BOLD}[Unique Identifier Column]${NC}"
    local unique_col
    unique_col=$(find_unique_column "$table")
    if [[ -n "$unique_col" ]]; then
        output "  Found: ${CYAN}${unique_col}${NC}"
    else
        output "  ${YELLOW}None found - will use timestamp range only${NC}"
    fi

    # ── Data checksum ──────────────────────────────────────────────────────
    output ""
    output "  ${BOLD}[Data Integrity Check]${NC}"

    local common_cols
    common_cols=$(get_common_columns "$table")

    if [[ -z "$common_cols" ]]; then
        output "  ${RED}No common columns ❌${NC}"
        table_result="FAIL"
    else
        local col_count
        col_count=$(echo "$common_cols" | grep -c . || true)
        output "  Common columns : ${col_count}"

        local limit_clause=""
        if [[ "$SAMPLE_MODE" == "true" ]]; then
            limit_clause="LIMIT ${SAMPLE_SIZE}"
            output "  Mode: Sample (${SAMPLE_SIZE} rows)"
        else
            output "  Mode: Full table checksum"
        fi

        output "  Building chunked checksum (30 cols/chunk)..."

        local cs_sql_old cs_sql_new old_checksum new_checksum
        cs_sql_old=$(build_chunked_checksum_sql \
            "$table" "$OLD_SCHEMA" "$common_cols" "$where_old" "$limit_clause")
        cs_sql_new=$(build_chunked_checksum_sql \
            "$table" "$NEW_SCHEMA" "$common_cols" "$where_new" "$limit_clause")

        output "  Computing OLD checksum..."
        old_checksum=$(run_old "$cs_sql_old" | tr -d '[:space:]')
        output "  Computing NEW checksum..."
        new_checksum=$(run_new "$cs_sql_new" | tr -d '[:space:]')

        output "  OLD MD5 : ${old_checksum:-ERROR}"
        output "  NEW MD5 : ${new_checksum:-ERROR}"

        if [[ -z "$old_checksum" || -z "$new_checksum" || \
              "$old_checksum" == "ERROR" || "$new_checksum" == "ERROR" ]]; then
            output "  Status  : ${RED}ERROR computing checksum ${NC}"
            output "  ${YELLOW}Check: ${LOG_FILE}${NC}"
            table_result="FAIL"

        elif [[ "$old_checksum" == "$new_checksum" ]]; then
            output "  Status  : ${GREEN}DATA MATCH ${NC}"

        else
            output "  Status  : ${RED}DATA MISMATCH ${NC}"
            table_result="FAIL"

            # ── Find and dump missing rows ─────────────────────────────────
            if [[ -n "$unique_col" ]]; then
                # Get columns in original order for dump
                local all_cols_ordered
                all_cols_ordered=$(get_old_columns_ordered "$table")

                find_and_dump_missing \
                    "$table" "$unique_col" \
                    "$where_old" "$where_new" \
                    "$all_cols_ordered"
            else
                output ""
                output "  ${YELLOW}No unique column for row-level diff${NC}"
                output "  ${YELLOW}Use --ts-col or ensure table has id/uniquenum column${NC}"

                # Still dump all OLD rows within cutoff as fallback
                output ""
                output "  ${YELLOW}Dumping ALL OLD rows within cutoff as fallback...${NC}"
                dump_all_old_rows "$table" "$where_old"
            fi
        fi
    fi

    # ── Timestamp range ────────────────────────────────────────────────────
    if [[ -n "$ts_col" ]]; then
        output ""
        output "  ${BOLD}[Timestamp Range]${NC}"
        local old_min old_max new_min new_max
        old_min=$(run_old "
            SELECT TO_CHAR(MIN(\"${ts_col}\"), 'YYYY-MM-DD HH24:MI:SS')
            FROM \"${OLD_SCHEMA}\".\"${table}\" ${where_old};
        " | tr -d '[:space:]')
        old_max=$(run_old "
            SELECT TO_CHAR(MAX(\"${ts_col}\"), 'YYYY-MM-DD HH24:MI:SS')
            FROM \"${OLD_SCHEMA}\".\"${table}\" ${where_old};
        " | tr -d '[:space:]')
        new_min=$(run_new "
            SELECT TO_CHAR(MIN(\"${ts_col}\"), 'YYYY-MM-DD HH24:MI:SS')
            FROM \"${NEW_SCHEMA}\".\"${table}\" ${where_new};
        " | tr -d '[:space:]')
        new_max=$(run_new "
            SELECT TO_CHAR(MAX(\"${ts_col}\"), 'YYYY-MM-DD HH24:MI:SS')
            FROM \"${NEW_SCHEMA}\".\"${table}\" ${where_new};
        " | tr -d '[:space:]')
        output "  OLD: MIN=${old_min}  MAX=${old_max}"
        output "  NEW: MIN=${new_min}  MAX=${new_max}"
        if [[ "$old_min" == "$new_min" && "$old_max" == "$new_max" ]]; then
            output "  Status : ${GREEN}Range matches ${NC}"
        else
            output "  Status : ${YELLOW}Range differs ${NC}"
        fi
    fi

    # ── Sequence check ─────────────────────────────────────────────────────
    output ""
    output "  ${BOLD}[Sequence Check]${NC}"
    local seq_data
    seq_data=$(run_new "
        SELECT column_name, column_default
        FROM information_schema.columns
        WHERE table_schema  = '${NEW_SCHEMA}'
          AND table_name    = '${table}'
          AND column_default LIKE 'nextval%';
    ")

    if [[ -z "$seq_data" ]]; then
        output "  No sequence columns"
    else
        while IFS='|' read -r col_name col_default; do
            [[ -z "$col_name" ]] && continue
            local seq_name seq_last max_id
            seq_name=$(echo "$col_default" | grep -oP "nextval\('\K[^':]+" || true)
            [[ -z "$seq_name" ]] && continue
            seq_last=$(run_new "SELECT last_value FROM \"${seq_name}\";" \
                2>/dev/null | tr -d '[:space:]' || echo "N/A")
            max_id=$(run_new "
                SELECT COALESCE(MAX(\"${col_name}\")::TEXT,'0')
                FROM \"${NEW_SCHEMA}\".\"${table}\";
            " | tr -d '[:space:]')
            output "  Column=${col_name}  Sequence=${seq_name}  LastVal=${seq_last}  MaxID=${max_id}"
            if [[ "$seq_last" =~ ^[0-9]+$ && "$max_id" =~ ^[0-9]+$ ]]; then
                if [[ "$seq_last" -ge "$max_id" ]]; then
                    output "  Status : ${GREEN}OK ${NC}"
                else
                    output "  Status : ${RED}SEQUENCE BEHIND MAX ID - INSERTs will fail!${NC}"
                    table_result="FAIL"
                fi
            fi
        done <<< "$seq_data"
    fi

    # ── Final result ───────────────────────────────────────────────────────
    output ""
    if [[ "$table_result" == "PASS" ]]; then
        output "  ${GREEN}${BOLD}RESULT: PASSED ${NC}"
        PASSED=$((PASSED + 1))
        log "PASS: $table"
    else
        output "  ${RED}${BOLD}RESULT: FAILED ${NC}"
        FAILED=$((FAILED + 1))
        log "FAIL: $table"
    fi
}

# ─────────────────────────────────────────────────────────────────────────────
# FALLBACK: dump all OLD rows when no unique column
# ─────────────────────────────────────────────────────────────────────────────
dump_all_old_rows() {
    local table="$1" where_old="$2"
    local csv_file="${DUMP_DIR}/${table}_all_old_rows.csv"
    local sql_file="${DUMP_DIR}/${table}_all_old_rows.sql"

    output "  Dumping all OLD rows to: ${CYAN}${csv_file}${NC}"

    PGPASSWORD="$OLD_PASS" psql \
        -h "$OLD_HOST" -p "$OLD_PORT" \
        -U "$OLD_USER" -d "$OLD_DB" \
        -X -q --csv \
        -c "SELECT * FROM \"${OLD_SCHEMA}\".\"${table}\" ${where_old} LIMIT ${MAX_DUMP_ROWS};" \
        > "$csv_file" 2>>"$LOG_FILE"

    [[ -s "$csv_file" ]] && \
        output "  ${GREEN}Dumped -> ${csv_file}${NC}" || \
        output "  ${RED}Dump failed${NC}"
}

# ─────────────────────────────────────────────────────────────────────────────
# SUMMARY
# ─────────────────────────────────────────────────────────────────────────────
print_summary() {
    output ""
    output "${BOLD}${BLUE}$(printf '=%.0s' {1..70})${NC}"
    output "${BOLD}${BLUE}  MIGRATION VERIFICATION SUMMARY${NC}"
    output "${BOLD}${BLUE}$(printf '=%.0s' {1..70})${NC}"
    output ""
    output "  Total   : ${TOTAL}"
    output "  ${GREEN}Passed  : ${PASSED}${NC}"
    output "  ${RED}Failed  : ${FAILED}${NC}"
    output "  ${YELLOW}Skipped : ${SKIPPED}${NC}"
    output ""

    if [[ $FAILED -eq 0 && $SKIPPED -eq 0 ]]; then
        output "  ${GREEN}${BOLD} ALL MIGRATED DATA VERIFIED SUCCESSFULLY${NC}"
    elif [[ $FAILED -gt 0 ]]; then
        output "  ${RED}${BOLD}❌ MIGRATION ISSUES FOUND${NC}"
        output ""
        output "  ${BOLD}Output files:${NC}"
        output "  Report    : ${REPORT_FILE}"
        output "  Log       : ${LOG_FILE}"
        output "  Dumps     : ${DUMP_DIR}/"
        output "  Mismatches: ${MISMATCH_DIR}/"
        output ""
        output "  ${BOLD}To restore missing rows:${NC}"
        output "  ${CYAN}psql -h ${NEW_HOST} -U ${NEW_USER} -d ${NEW_DB} -f ${DUMP_DIR}/<table>_missing.sql${NC}"
    fi
    output "${BOLD}${BLUE}$(printf '=%.0s' {1..70})${NC}"
}

# ─────────────────────────────────────────────────────────────────────────────
# MAIN
# ─────────────────────────────────────────────────────────────────────────────
main() {
    parse_args "$@"
    validate_args
    setup

    output ""
    output "${BOLD}${BLUE}$(printf '=%.0s' {1..70})${NC}"
    output "${BOLD}${BLUE}  PostgreSQL Migration Verification Tool${NC}"
    output "${BOLD}${BLUE}  $(date '+%Y-%m-%d %H:%M:%S')${NC}"
    output "${BOLD}${BLUE}$(printf '=%.0s' {1..70})${NC}"
    output ""
    output "  OLD         : ${OLD_USER}@${OLD_HOST}:${OLD_PORT}/${OLD_DB} [${OLD_SCHEMA}]"
    output "  NEW         : ${NEW_USER}@${NEW_HOST}:${NEW_PORT}/${NEW_DB} [${NEW_SCHEMA}]"
    output "  MODE        : $([[ "$SAMPLE_MODE" == "true" ]] && echo "Sample (${SAMPLE_SIZE} rows)" || echo "Full Checksum")"
    output "  DUMP FORMAT : ${DUMP_FORMAT}"
    output "  MAX DUMP    : ${MAX_DUMP_ROWS} rows"
    [[ -n "$MIGRATION_CUTOFF" ]] && output "  CUTOFF      : ${MIGRATION_CUTOFF}"
    [[ -n "$FORCE_TS_COL"     ]] && output "  TS COL      : ${FORCE_TS_COL}"
    output "  OUTPUT DIR  : ${OUTPUT_DIR}"

    test_connections

    output ""
    output "${BOLD}${BLUE}=== Tables to Verify ===${NC}"

    local tables_to_check=()
    if [[ -n "$SPECIFIC_TABLES" ]]; then
        IFS=',' read -ra tables_to_check <<< "$SPECIFIC_TABLES"
        output "  Specified: ${SPECIFIC_TABLES}"
    else
        local old_tables
        old_tables=$(run_old "
            SELECT table_name FROM information_schema.tables
            WHERE table_schema = '${OLD_SCHEMA}'
              AND table_type   = 'BASE TABLE'
            ORDER BY table_name;
        " | grep -v '^$')
        mapfile -t tables_to_check <<< "$old_tables"
        output "  Auto-discovered ${#tables_to_check[@]} tables from OLD"
    fi

    for table in "${tables_to_check[@]}"; do
        table=$(echo "$table" | tr -d '[:space:]')
        [[ -z "$table" ]] && continue
        compare_table "$table"
    done

    print_summary
    [[ $FAILED -gt 0 ]] && exit 1
    exit 0
}

main "$@"