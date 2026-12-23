WITH db_coll_check AS (
        select COUNT( DISTINCT (lower(datcollate),  lower(datctype), lower(pg_encoding_to_char(encoding)))) as enc
        FROM pg_database
)
SELECT
        :'HOST' as vip,
        SUBSTRING(version() from 'PostgreSQL (\d+)\.') AS version,
        CASE WHEN enc::INTEGER = 1 THEN 'default' ELSE 'custom' END as col_type
        FROM db_coll_check;