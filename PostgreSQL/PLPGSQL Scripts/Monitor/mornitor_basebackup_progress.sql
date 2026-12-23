-- track postgres basebackup progress

SELECT
	:'HOST' as vip,
    sr.pid,
    sr.phase,
    (
        SELECT COUNT(datname)
        FROM pg_database
        WHERE datistemplate = false
          AND datname NOT IN ('admindb', 'repmgr', 'postgres')
    ) AS db_count,
    pg_size_pretty(sr.backup_total) AS total_size,
    pg_size_pretty(sr.backup_streamed) AS streamed_size,
    age(now(), ps.backend_start) AS running_since,
    ROUND(sr.backup_streamed * 100.0 / NULLIF(sr.backup_total, 0), 2) AS percent_completed
FROM pg_stat_progress_basebackup sr
JOIN pg_stat_activity ps
  ON sr.pid = ps.pid
WHERE sr.phase IS NOT NULL
  AND ps.usename = 'repmgr1';
