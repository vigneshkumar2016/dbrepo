\pset pager 0
\x on

WITH wal_config AS (
    SELECT
        MAX(CASE WHEN name = 'max_wal_size'
            THEN setting::bigint * 1024 * 1024 END)             AS max_wal_size_bytes,
        MAX(CASE WHEN name = 'max_wal_size'
            THEN setting::bigint END)                           AS max_wal_size_mb,
        MAX(CASE WHEN name = 'wal_level'
            THEN setting END)                                   AS wal_level,
        MAX(CASE WHEN name = 'wal_compression'
            THEN setting END)                                   AS wal_compression,
        MAX(CASE WHEN name = 'wal_keep_size'
            THEN setting::bigint END)                           AS wal_keep_size_mb,
        MAX(CASE WHEN name = 'max_wal_senders'
            THEN setting::bigint END)                           AS max_wal_senders,
        MAX(CASE WHEN name = 'wal_sender_timeout'
            THEN setting::bigint END)                           AS wal_sender_timeout_ms
    FROM pg_settings
    WHERE name IN (
        'max_wal_size',
        'wal_level',
        'wal_compression',
        'wal_keep_size',
        'max_wal_senders',
        'wal_sender_timeout'
    )
),
replication_workers_config AS (
    SELECT
        MAX(CASE WHEN name = 'max_logical_replication_workers'
            THEN setting::bigint END)                           AS max_logical_replication_workers,
        MAX(CASE WHEN name = 'max_replication_slots'
            THEN setting::bigint END)                          AS max_replication_slots,
        MAX(CASE WHEN name = 'max_sync_workers_per_subscription'
            THEN setting::bigint END)                          AS max_sync_workers_per_subscription,
        MAX(CASE WHEN name = 'max_worker_processes'
            THEN setting::bigint END)                          AS max_worker_processes
    FROM pg_settings
    WHERE name IN (
        'max_logical_replication_workers',
        'max_replication_slots',
        'max_sync_workers_per_subscription',
        'max_worker_processes'
    )
),
network_config AS (
    SELECT
        100                                                     AS assumed_network_mbps,  -- ⚡ adjust to your network
        10                                                      AS assumed_wal_gen_mbps   -- ⚡ adjust to your workload
),
replication_slot_stats AS (
    SELECT
        COUNT(*)                                                AS total_slots,
        COUNT(*) FILTER (WHERE active = true)                   AS active_slots,
        COUNT(*) FILTER (WHERE active = false)                  AS inactive_slots,
        COUNT(*) FILTER (WHERE slot_type = 'logical')           AS logical_slots,
        COUNT(*) FILTER (WHERE slot_type = 'physical')          AS physical_slots,
        COALESCE(
            MAX(pg_wal_lsn_diff(pg_current_wal_lsn(), restart_lsn)),
        0)                                                      AS max_replication_lag_bytes
    FROM pg_replication_slots
),
replication_worker_stats AS (
    SELECT
        COUNT(*)                                                AS total_active_workers,
        COUNT(*) FILTER (
            WHERE application_name ILIKE '%logical%'
            OR    application_name ILIKE '%subscription%'
        )                                                       AS logical_workers,
        COUNT(*) FILTER (
            WHERE state = 'streaming'
        )                                                       AS streaming_workers,
        COUNT(*) FILTER (
            WHERE state = 'catchup'
        )                                                       AS catchup_workers,
        COALESCE(
            MAX(EXTRACT(EPOCH FROM (NOW() - backend_start))::bigint),
        0)                                                      AS longest_running_worker_secs
    FROM pg_stat_replication
),
subscription_stats AS (
    SELECT
        COUNT(*)                                                AS total_subscriptions,
        COUNT(*) FILTER (WHERE subenabled = true)               AS active_subscriptions,
        COUNT(*) FILTER (WHERE subenabled = false)              AS inactive_subscriptions,
        STRING_AGG(subname, ', ')                               AS subscription_names
    FROM pg_subscription
),
db_stats AS (
    SELECT
        COUNT(DISTINCT c.oid)                                   AS total_tables,
        COUNT(a.attname)                                        AS total_columns,
        SUM(pg_total_relation_size(c.oid))                      AS total_db_size_bytes,
        SUM(pg_relation_size(c.oid))                            AS total_table_size_bytes,
        SUM(pg_indexes_size(c.oid))                             AS total_index_size_bytes
    FROM
        pg_catalog.pg_class             c
        JOIN pg_catalog.pg_namespace    n ON n.oid = c.relnamespace
        JOIN pg_catalog.pg_attribute    a ON a.attrelid = c.oid
    WHERE
        c.relkind       = 'r'
        AND a.attnum    > 0
        AND NOT a.attisdropped
        AND n.nspname NOT IN (
            'pg_catalog',
            'information_schema',
            'pg_toast'
        )
),
blob_stats AS (
    SELECT
        COUNT(*) FILTER (
            WHERE t.typname IN ('oid', 'lo', 'bytea')
        )                                                       AS blob_columns,
        COALESCE(SUM(
            pg_total_relation_size(c.oid)
        ) FILTER (
            WHERE t.typname IN ('oid', 'lo', 'bytea')
        ), 0)                                                   AS blob_table_size_bytes
    FROM
        pg_catalog.pg_attribute         a
        JOIN pg_catalog.pg_class        c ON c.oid  = a.attrelid
        JOIN pg_catalog.pg_type         t ON t.oid  = a.atttypid
        JOIN pg_catalog.pg_namespace    n ON n.oid  = c.relnamespace
    WHERE
        c.relkind       = 'r'
        AND a.attnum    > 0
        AND NOT a.attisdropped
        AND n.nspname NOT IN (
            'pg_catalog',
            'information_schema',
            'pg_toast'
        )
),
replication_estimate AS (
    SELECT
        w.max_wal_size_bytes,
        w.max_wal_size_mb,
        w.wal_level,
        w.wal_compression,
        w.wal_keep_size_mb,
        w.max_wal_senders,
        w.wal_sender_timeout_ms,
        r.max_logical_replication_workers,
        r.max_replication_slots,
        r.max_sync_workers_per_subscription,
        r.max_worker_processes,
        s.total_slots,
        s.active_slots,
        s.inactive_slots,
        s.logical_slots,
        s.physical_slots,
        s.max_replication_lag_bytes,
        ws.total_active_workers,
        ws.logical_workers,
        ws.streaming_workers,
        ws.catchup_workers,
        ws.longest_running_worker_secs,
        sub.total_subscriptions,
        sub.active_subscriptions,
        sub.inactive_subscriptions,
        sub.subscription_names,
        d.total_tables,
        d.total_columns,
        d.total_db_size_bytes,
        d.total_table_size_bytes,
        d.total_index_size_bytes,
        b.blob_columns,
        b.blob_table_size_bytes,
        (d.total_db_size_bytes - b.blob_table_size_bytes)       AS effective_stream_size_bytes,
        (n.assumed_network_mbps * 1024 * 1024)                  AS network_bytes_per_sec,

        -- estimated WAL stream time (seconds)
        ROUND(
            w.max_wal_size_bytes::numeric /
            (n.assumed_network_mbps * 1024 * 1024), 2
        )                                                       AS wal_stream_time_secs,

        -- estimated full DB stream time (seconds)
        ROUND(
            (d.total_db_size_bytes - b.blob_table_size_bytes)::numeric /
            (n.assumed_network_mbps * 1024 * 1024), 2
        )                                                       AS db_stream_time_secs,

        -- available worker slots
        (r.max_logical_replication_workers - ws.total_active_workers)
                                                                AS available_worker_slots,

        -- available replication slots
        (r.max_replication_slots - s.total_slots)               AS available_replication_slots

    FROM
        wal_config              w,
        replication_workers_config r,
        network_config          n,
        replication_slot_stats  s,
        replication_worker_stats ws,
        subscription_stats      sub,
        db_stats                d,
        blob_stats              b
)
SELECT
    -- =============================================
    -- DATABASE INFO
    -- =============================================
    current_database()                                          AS database_name,

    -- =============================================
    -- WAL CONFIGURATION
    -- =============================================
    wal_level,
    wal_compression,
    pg_size_pretty(max_wal_size_bytes)                          AS max_wal_size,
    pg_size_pretty(wal_keep_size_mb * 1024 * 1024)              AS wal_keep_size,
    max_wal_senders,
    CONCAT(ROUND(wal_sender_timeout_ms / 1000.0), 's')          AS wal_sender_timeout,

    -- =============================================
    -- WORKER & SLOT CONFIGURATION
    -- =============================================
    max_logical_replication_workers,
    max_replication_slots,
    max_sync_workers_per_subscription,
    max_worker_processes,
    total_active_workers,
    available_worker_slots,
    CASE
        WHEN available_worker_slots <= 0
            THEN 'No Workers Available — Increase max_logical_replication_workers'
        WHEN available_worker_slots <= 2
            THEN 'Low Worker Slots — Consider increasing max_logical_replication_workers'
        ELSE
            'Sufficient Workers Available'
    END                                                         AS worker_slot_status,

    -- =============================================
    -- REPLICATION SLOT STATUS
    -- =============================================
    total_slots,
    active_slots,
    inactive_slots,
    logical_slots,
    physical_slots,
    available_replication_slots,
    pg_size_pretty(max_replication_lag_bytes)                   AS max_replication_lag,
    CASE
        WHEN available_replication_slots <= 0
            THEN 'No Slots Available — Increase max_replication_slots'
        WHEN inactive_slots > 0
            THEN 'Inactive Slots Found — May cause WAL bloat'
        ELSE
            'Slots Healthy'
    END                                                         AS slot_status,

    -- =============================================
    -- ACTIVE REPLICATION WORKERS
    -- =============================================
    logical_workers,
    streaming_workers,
    catchup_workers,
    CONCAT(
        FLOOR(longest_running_worker_secs / 3600), 'h ',
        FLOOR((longest_running_worker_secs % 3600) / 60), 'm ',
        longest_running_worker_secs % 60, 's'
    )                                                           AS longest_running_worker,

    -- =============================================
    -- SUBSCRIPTION STATUS
    -- =============================================
    total_subscriptions,
    active_subscriptions,
    inactive_subscriptions,
    COALESCE(subscription_names, 'No Subscriptions Found')      AS subscription_names,

    -- =============================================
    -- DATABASE SIZE & OBJECT STATS
    -- =============================================
    pg_size_pretty(total_db_size_bytes)                         AS total_db_size,
    pg_size_pretty(total_table_size_bytes)                      AS total_table_size,
    pg_size_pretty(total_index_size_bytes)                      AS total_index_size,
    pg_size_pretty(blob_table_size_bytes)                       AS blob_data_size,
    pg_size_pretty(effective_stream_size_bytes)                 AS effective_stream_size,
    total_tables,
    total_columns,
    blob_columns,

    -- =============================================
    -- STREAM TIME ESTIMATES
    -- =============================================
    CONCAT(
        FLOOR(wal_stream_time_secs / 3600), 'h ',
        FLOOR((wal_stream_time_secs % 3600) / 60), 'm ',
        ROUND(wal_stream_time_secs % 60), 's'
    )                                                           AS approx_wal_stream_time,

    CONCAT(
        FLOOR(db_stream_time_secs / 3600), 'h ',
        FLOOR((db_stream_time_secs % 3600) / 60), 'm ',
        ROUND(db_stream_time_secs % 60), 's'
    )                                                           AS approx_db_stream_time,

    -- =============================================
    -- COMPATIBILITY & RECOMMENDATION
    -- =============================================
    CASE
        WHEN wal_level != 'logical'
            THEN 'NOT Compatible — wal_level must be set to logical'
        WHEN blob_columns > 0
            THEN 'NOT Compatible — Contains BLOB/OID types'
        ELSE
            'Compatible — Safe to Stream'
    END                                                         AS replication_compatibility,

    CASE
        WHEN wal_level != 'logical'
            THEN 'Critical — Set wal_level = logical in postgresql.conf and restart'
        WHEN blob_columns > 0 AND db_stream_time_secs > 3600
            THEN 'High Risk — Incompatible types + Long stream time. Migrate BLOB types first.'
        WHEN blob_columns > 0 AND db_stream_time_secs <= 3600
            THEN 'Medium Risk — Incompatible types found. Resolve before replication.'
        WHEN available_worker_slots <= 0
            THEN 'Medium Risk — No worker slots available. Increase max_logical_replication_workers.'
        WHEN available_replication_slots <= 0
            THEN 'Medium Risk — No replication slots available. Increase max_replication_slots.'
        WHEN blob_columns = 0 AND db_stream_time_secs > 3600
            THEN '🟡 Low Risk — Compatible but long stream time. Schedule during off-peak hours.'
        ELSE
            'Good to Go — All checks passed.'
    END                                                         AS recommendation

FROM replication_estimate;