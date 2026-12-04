"""Rebuild every product's search document (vector + normalised trigram columns) and drop cached vocabulary.

    uv run python manage.py reindex_search [--batch 200]
"""
from django.core.management.base import BaseCommand

from catalog.models import Product
from catalog.services.products import refresh_denormalised
from catalog.services.search import invalidate_vocab


class Command(BaseCommand):
    help = "Reindex search for every product (safe to re-run)."

    def add_arguments(self, parser):
        parser.add_argument("--batch", type=int, default=200)

    def handle(self, *args, batch: int, **opts):
        ids = list(Product.objects.filter(deleted_at__isnull=True).order_by("id").values_list("id", flat=True))
        for i in range(0, len(ids), batch):
            for p in Product.objects.filter(id__in=ids[i : i + batch]).select_related("brand"):
                refresh_denormalised(p)
            self.stdout.write(f"  {min(i + batch, len(ids))}/{len(ids)}")
        invalidate_vocab()
        self.stdout.write(self.style.SUCCESS(f"Reindexed {len(ids)} products."))
