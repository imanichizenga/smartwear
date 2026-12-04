"""Search v2: an immutable unaccent wrapper, normalised trigram columns and their GIN indexes (built CONCURRENTLY,
so the migration never locks the products table). Run `manage.py reindex_search` afterwards to fill them."""
from django.contrib.postgres.indexes import GinIndex
from django.contrib.postgres.operations import AddIndexConcurrently
from django.db import migrations, models

UNACCENT_FN = """
CREATE OR REPLACE FUNCTION sw_unaccent(text) RETURNS text
LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT
AS $$ SELECT public.unaccent('public.unaccent'::regdictionary, $1) $$;
"""


class Migration(migrations.Migration):
    atomic = False
    dependencies = [("catalog", "0002_seed_taxonomy")]
    operations = [
        migrations.RunSQL("CREATE EXTENSION IF NOT EXISTS unaccent;", migrations.RunSQL.noop),
        migrations.RunSQL(UNACCENT_FN, "DROP FUNCTION IF EXISTS sw_unaccent(text);"),
        migrations.AddField("product", "search_title", models.TextField(blank=True, default="", help_text="Normalised title + Swahili title (lowercase, no accents) for typo-tolerant matching")),
        migrations.AddField("product", "search_norm", models.TextField(blank=True, default="", help_text="Normalised search_text for typo-tolerant matching")),
        AddIndexConcurrently("product", GinIndex(name="product_stitle_trgm", fields=["search_title"], opclasses=["gin_trgm_ops"])),
        AddIndexConcurrently("product", GinIndex(name="product_snorm_trgm", fields=["search_norm"], opclasses=["gin_trgm_ops"])),
        migrations.RunSQL(
            "CREATE INDEX CONCURRENTLY IF NOT EXISTS brand_name_norm_trgm ON catalog_brand USING gin (sw_unaccent(lower(name)) gin_trgm_ops);",
            "DROP INDEX CONCURRENTLY IF EXISTS brand_name_norm_trgm;",
        ),
    ]
