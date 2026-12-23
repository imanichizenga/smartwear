"""Add fits under existing Jeans categories without changing merchant edits."""
from django.core.management.base import BaseCommand, CommandError
from django.db import transaction

from catalog.models import Category
from catalog.services import categories


class Command(BaseCommand):
    help = "Add jeans fits to the men's and women's departments. Safe to run again."

    @transaction.atomic
    def handle(self, *args, **options):
        common = ("Straight Leg", "Slim Fit", "Skinny", "Relaxed Fit", "Baggy", "Wide Leg", "Bootcut")
        added = 0
        for slug, fits in (
            ("men-jeans", (*common, "Tapered")),
            ("women-jeans", (*common, "Flared", "Mom Jeans", "Boyfriend Jeans")),
        ):
            parent = Category.objects.select_for_update().filter(slug=slug, archived_at=None).first()
            if parent is None:
                raise CommandError(f"Missing active category {slug}")
            for fit in fits:
                if Category.objects.filter(parent=parent, name__iexact=fit).exists():
                    continue
                categories.create({"parentId": parent.id, "name": fit}, admin=None)
                added += 1
        self.stdout.write(f"Added {added} jeans categories.")
