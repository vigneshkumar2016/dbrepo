WITH ram AS (
    SELECT CEIL(
        (substring(pg_read_file('/proc/meminfo') 
                   FROM 'MemTotal:\s+([0-9]+)')::bigint * 1024) / (1024^3)::numeric
    ) AS total_ram_gb
),
cpu AS (
    SELECT 
        (substring(pg_read_file('/proc/cpuinfo') 
                   FROM 'cpu cores\s*:\s*([0-9]+)'))::int AS cores,
        (substring(pg_read_file('/proc/cpuinfo') 
                   FROM 'siblings\s*:\s*([0-9]+)'))::int AS threads
),
ht AS (
    SELECT CASE 
             WHEN threads > cores THEN 'Enabled'
             ELSE 'Disabled'
           END AS hyperthreading
    FROM cpu
),
dbsize AS (
    SELECT pg_size_pretty(SUM(pg_database_size(datname))) AS total_db_size
    FROM pg_database
    WHERE datistemplate = false
      AND datname NOT IN ('postgres', 'admindb')
)
SELECT 
    :'HOST' AS vip,
    f.name,
    f.setting,
    r.total_ram_gb,
    c.cores,
    c.threads,
    h.hyperthreading,
    d.total_db_size
FROM pg_file_settings f
CROSS JOIN ram r
CROSS JOIN cpu c
CROSS JOIN ht h
CROSS JOIN dbsize d
WHERE f.name = 'shared_buffers';

