-- ============================================================================
-- gp-data-map: Core Statistics Functions
-- Platform: Greenplum 6 / PostgreSQL 9.4.26
-- ============================================================================
-- Functions for collecting per-column statistics: nulls, distinct count,
-- value ranges, cardinality, and format detection.
-- ============================================================================

-- 1. Count NULLs in a column (called via EXECUTE with dynamic SQL)
CREATE OR REPLACE FUNCTION _gpdm_count_nulls(
    p_table_oid oid,
    p_attnum    smallint
) RETURNS bigint AS $$
    SELECT count(*) FILTER (WHERE ctid IS NOT NULL AND (p_attnum)::text = 'NULL')
    FROM (SELECT * FROM pg_class WHERE oid = p_table_oid LIMIT 0) t
$$ LANGUAGE sql;

-- Practical null counter using dynamic SQL
CREATE OR REPLACE FUNCTION _gpdm_null_count(
    p_schema text,
    p_table  text,
    p_col    text
) RETURNS bigint AS $$
DECLARE
    q_col text;
    result bigint;
BEGIN
    -- Quote identifier safely
    q_col := quote_ident(p_col);
    EXECUTE format(
        'SELECT count(*) FROM %I.%I WHERE %I IS NULL',
        p_schema, p_table, q_col
    ) INTO result;
    RETURN result;
END;
$$ LANGUAGE plpgsql STABLE;

-- 2. Count distinct non-NULL values
CREATE OR REPLACE FUNCTION _gpdm_distinct_count(
    p_schema text,
    p_table  text,
    p_col    text
) RETURNS bigint AS $$
DECLARE
    q_col text;
    result bigint;
BEGIN
    q_col := quote_ident(p_col);
    EXECUTE format(
        'SELECT count(DISTINCT %I) FROM %I.%I WHERE %I IS NOT NULL',
        q_col, p_schema, p_table, q_col
    ) INTO result;
    RETURN result;
END;
$$ LANGUAGE plpgsql STABLE;

-- 3. Get min / max / avg / median for numeric columns
CREATE OR REPLACE FUNCTION _gpdm_numeric_stats(
    p_schema text,
    p_table  text,
    p_col    text
) RETURNS TABLE (
    col_min     numeric,
    col_max     numeric,
    col_avg     numeric,
    col_median  numeric
) AS $$
DECLARE
    q_col text;
BEGIN
    q_col := quote_ident(p_col);
    RETURN QUERY EXECUTE format(
        $q$
        SELECT
            min(%I)::numeric,
            max(%I)::numeric,
            avg(%I)::numeric,
            _gpdm_median_numeric('%1$s', '%2$s', '%3$s')
        FROM %I.%I
        WHERE %I IS NOT NULL
        $q$,
        p_schema, p_table, q_col, p_schema, p_table, q_col
    );
END;
$$ LANGUAGE plpgsql STABLE;

-- 4. Get min / max / avg for text columns (string length stats)
CREATE OR REPLACE FUNCTION _gpdm_text_stats(
    p_schema text,
    p_table  text,
    p_col    text
) RETURNS TABLE (
    col_min_len   integer,
    col_max_len   integer,
    col_avg_len   numeric,
    col_median_len integer,
    col_min_val   text,
    col_max_val   text
) AS $$
DECLARE
    q_col text;
    v_median_len integer;
BEGIN
    q_col := quote_ident(p_col);

    -- Get basic length stats
    EXECUTE format(
        $q$
        SELECT
            min(length(%I))::integer,
            max(length(%I))::integer,
            avg(length(%I))::numeric,
            min(%I)::text,
            max(%I)::text
        FROM %I.%I
        WHERE %I IS NOT NULL AND length(%I) > 0
        $q$,
        q_col, q_col, q_col, q_col, p_schema, p_table, q_col, q_col
    ) INTO text_min_len, text_max_len, text_avg_len, text_min_val, text_max_val;

    -- Median length: PG 9.4 compatible
    EXECUTE format(
        $q$
        SELECT length(%I)::integer
        FROM (
            SELECT length(%I) AS ln
            FROM %2$I.%3$I
            WHERE %I IS NOT NULL AND length(%I) > 0
            ORDER BY ln
            LIMIT 2
            OFFSET (
                SELECT (count(*) - 1) / 2
                FROM %2$I.%3$I
                WHERE %I IS NOT NULL AND length(%I) > 0
            )
        ) sub
        ORDER BY ln
        LIMIT 1
        $q$,
        q_col, p_schema, p_table, q_col, q_col, p_schema, p_table, q_col, q_col
    ) INTO v_median_len;

    col_min_len := text_min_len;
    col_max_len := text_max_len;
    col_avg_len := text_avg_len;
    col_median_len := COALESCE(v_median_len, 0);
    col_min_val := text_min_val;
    col_max_val := text_max_val;

    RETURN NEXT;
END;
$$ LANGUAGE plpgsql STABLE;

-- 5. Get date/time range statistics
CREATE OR REPLACE FUNCTION _gpdm_date_stats(
    p_schema text,
    p_table  text,
    p_col    text
) RETURNS TABLE (
    col_min      timestamp,
    col_max      timestamp,
    col_median   timestamp,
    col_avg_days_from_epoch  numeric
) AS $$
DECLARE
    q_col text;
BEGIN
    q_col := quote_ident(p_col);

    RETURN QUERY EXECUTE format(
        $q$
        SELECT
            min(%I),
            max(%I),
            _gpdm_median_timestamp('%1$s', '%2$s', '%3$s'),
            avg(extract(epoch FROM %I))
        FROM %I.%I
        WHERE %I IS NOT NULL
        $q$,
        p_schema, p_table, q_col, q_col, p_schema, p_table, q_col
    );
END;
$$ LANGUAGE plpgsql STABLE;

-- 6. Boolean column statistics
CREATE OR REPLACE FUNCTION _gpdm_bool_stats(
    p_schema text,
    p_table  text,
    p_col    text
) RETURNS TABLE (
    true_count  bigint,
    false_count bigint,
    true_pct    numeric,
    false_pct   numeric
) AS $$
DECLARE
    q_col   text;
    total   bigint;
    t_count bigint;
BEGIN
    q_col := quote_ident(p_col);
    EXECUTE format(
        'SELECT count(*) FROM %I.%I WHERE %I IS NOT NULL',
        p_schema, p_table, q_col
    ) INTO total;

    EXECUTE format(
        'SELECT count(*) FROM %I.%I WHERE %I = true',
        p_schema, p_table, q_col
    ) INTO t_count;

    SELECT t_count, total - t_count,
           round((t_count::numeric / nullif(total,0)) * 100, 2),
           round(((total - t_count)::numeric / nullif(total,0)) * 100, 2)
    INTO true_count, false_count, true_pct, false_pct;

    RETURN NEXT;
END;
$$ LANGUAGE plpgsql STABLE;

-- 7. Format detection: count regex pattern matches in a sample
--    Returns count of values matching the given regex
CREATE OR REPLACE FUNCTION _gpdm_format_match_count(
    p_schema text,
    p_table  text,
    p_col    text,
    p_pattern text
) RETURNS bigint AS $$
DECLARE
    q_col   text;
    result  bigint;
BEGIN
    q_col := quote_ident(p_col);
    EXECUTE format(
        $q$
        SELECT count(*)
        FROM (
            SELECT %I FROM %I.%I WHERE %I IS NOT NULL AND %I ~ %L
        ) t
        $q$,
        q_col, p_schema, p_table, q_col, q_col, p_pattern
    ) INTO result;
    RETURN result;
END;
$$ LANGUAGE plpgsql STABLE;

-- 8. Get top-N most frequent values
CREATE OR REPLACE FUNCTION _gpdm_top_values(
    p_schema text,
    p_table  text,
    p_col    text,
    p_limit  integer DEFAULT 20
) RETURNS TABLE (
    val      text,
    cnt      bigint,
    pct      numeric
) AS $$
DECLARE
    q_col text;
    total bigint;
BEGIN
    q_col := quote_ident(p_col);
    EXECUTE format(
        'SELECT count(*) FROM %I.%I WHERE %I IS NOT NULL',
        p_schema, p_table, q_col
    ) INTO total;

    RETURN QUERY EXECUTE format(
        $q$
        SELECT
            %I::text,
            count(*)::bigint,
            round((count(*)::numeric / NULLIF(%2$s, 0)) * 100, 4)
        FROM %I.%I
        WHERE %I IS NOT NULL
        GROUP BY %I
        ORDER BY count(*) DESC
        LIMIT %3$s
        $q$,
        q_col, 'total', p_limit, p_schema, p_table, q_col, q_col
    );
END;
$$ LANGUAGE plpgsql STABLE;

-- 9. Get length distribution for text columns
CREATE OR REPLACE FUNCTION _gpdm_length_distribution(
    p_schema text,
    p_table  text,
    p_col    text,
    p_buckets integer DEFAULT 10
) RETURNS TABLE (
    bucket_from integer,
    bucket_to   integer,
    cnt         bigint,
    pct         numeric
) AS $$
DECLARE
    q_col  text;
    total  bigint;
    mmin   integer;
    mmax   integer;
    bsize  numeric;
BEGIN
    q_col := quote_ident(p_col);
    EXECUTE format(
        'SELECT count(*), min(length(%I)), max(length(%I))
         FROM %I.%I WHERE %I IS NOT NULL AND length(%I) > 0',
        q_col, q_col, p_schema, p_table, q_col, q_col
    ) INTO total, mmin, mmax;

    bsize := greatest(1, ceil((nullif(mmax, mmin) / p_buckets::numeric)));

    RETURN QUERY EXECUTE format(
        $q$
        SELECT
            (bucket * %8$n)::integer AS bucket_from,
            ((bucket + 1) * %8$n)::integer AS bucket_to,
            cnt,
            round((cnt::numeric / NULLIF(%1$s, 0)) * 100, 4) AS pct
        FROM (
            SELECT
                floor(length(%2$I) / %8$n)::integer AS bucket,
                count(*)::bigint AS cnt
            FROM %3$I.%4$I
            WHERE %2$I IS NOT NULL AND length(%2$I) > 0
            GROUP BY bucket
        ) sub
        ORDER BY bucket_from
        $q$,
        total, q_col, p_schema, p_table, bsize
    );
END;
$$ LANGUAGE plpgsql STABLE;

-- ============================================================================
-- PG 9.4 compatible median function (percentile_cont WITHIN GROUP is PG 9.5+)
-- ============================================================================

CREATE OR REPLACE FUNCTION _gpdm_median_numeric(
    p_schema text,
    p_table  text,
    p_col    text
) RETURNS numeric AS $$
DECLARE
    q_col text;
    result numeric;
BEGIN
    q_col := quote_ident(p_col);
    EXECUTE format(
        $q$
        SELECT (%I)::numeric
        FROM (
            SELECT %I
            FROM %2$I.%3$I
            WHERE %I IS NOT NULL
            ORDER BY %I
            LIMIT 2
            OFFSET (
                SELECT (count(*) - 1) / 2
                FROM %2$I.%3$I
                WHERE %I IS NOT NULL
            )
        ) sub
        ORDER BY 1
        LIMIT 1
        $q$,
        q_col, p_schema, p_table, q_col, q_col, p_schema, p_table, q_col
    ) INTO result;
    RETURN COALESCE(result, 0);
END;
$$ LANGUAGE plpgsql STABLE;

CREATE OR REPLACE FUNCTION _gpdm_median_timestamp(
    p_schema text,
    p_table  text,
    p_col    text
) RETURNS timestamp AS $$
DECLARE
    q_col text;
    result timestamp;
BEGIN
    q_col := quote_ident(p_col);
    EXECUTE format(
        $q$
        SELECT %I
        FROM (
            SELECT %I
            FROM %2$I.%3$I
            WHERE %I IS NOT NULL
            ORDER BY %I
            LIMIT 2
            OFFSET (
                SELECT (count(*) - 1) / 2
                FROM %2$I.%3$I
                WHERE %I IS NOT NULL
            )
        ) sub
        ORDER BY 1
        LIMIT 1
        $q$,
        q_col, p_schema, p_table, q_col, q_col, p_schema, p_table, q_col
    ) INTO result;
    RETURN result;
END;
$$ LANGUAGE plpgsql STABLE;
