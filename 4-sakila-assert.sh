# Build-time assertion: fail the image build unless the database that was just
# loaded is the Sakila this image promises: exactly 16 tables + 7 views, with
# data in them (actor = 200 rows; film_text = 1000 rows, populated by the
# triggers on film).
#
# The stock MySQL entrypoint sources this file (it is deliberately NOT
# executable) after the SQL init files, while the temporary server is still up,
# so docker_process_sql and the entrypoint's `set -eo pipefail` are in effect:
# a failing query, or the `exit 1` below, fails the entrypoint and so the build.

sakila_expected="16,7,200,1000"
sakila_actual="$(docker_process_sql --database=sakila --batch --skip-column-names <<'SQL'
SELECT CONCAT_WS(',',
  (SELECT COUNT(*) FROM information_schema.tables
    WHERE table_schema = 'sakila' AND table_type = 'BASE TABLE'),
  (SELECT COUNT(*) FROM information_schema.tables
    WHERE table_schema = 'sakila' AND table_type = 'VIEW'),
  (SELECT COUNT(*) FROM actor),
  (SELECT COUNT(*) FROM film_text));
SQL
)"

echo "sakila tables,views,actor rows,film_text rows: ${sakila_actual} (expected ${sakila_expected})"
if [ "${sakila_actual}" != "${sakila_expected}" ]; then
  echo "ERROR: sakila assertion failed: unexpected object or row counts; refusing to bake this image" >&2
  exit 1
fi

# Proof for the Dockerfile that this check really ran (it tests for this file).
touch /tmp/sakila-verified
