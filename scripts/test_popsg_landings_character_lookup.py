"""Exercise the Sesame lookup from the migration with synthetic source references."""
import sqlite3
import unittest
from pathlib import Path


class SesameLookupTest(unittest.TestCase):
    def test_only_current_netx_reference_matches(self):
        migrations = Path(__file__).resolve().parents[1] / "supabase" / "migrations"
        migration = next(migrations.glob("20261225152000_*.sql")).read_text()
        lookup = migration.split("-- Sesame Workshop (NetX)", 1)[1].split("union all", 1)[0]
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.executescript("""
            attach ':memory:' as plm;
            attach ':memory:' as core;
            create table sgf(id, fn);
            create table plm.sesame_asset(capture_id, asset_source_id, sku_sg_file_key);
            create table plm.sesame_asset_character(capture_id, asset_source_id, field_generation, value_key);
            create table core.taxonomy_source_ref(
                entity_schema, entity_table, source_table, source_system, source_id, entity_id, missing_since
            );
            insert into sgf values (1, 'sample');
            insert into plm.sesame_asset values (2, 'asset', 'sample');
            insert into plm.sesame_asset_character values (2, 'asset', 'current', 'example');
        """)
        for system, key, character in (
            ("sesame_netx", "current:example", "expected"),
            ("other", "current:example", "other source"),
            ("sesame_netx", "example", "bare key"),
        ):
            db.execute("""
                insert into core.taxonomy_source_ref values
                ('core', 'character', 'plm.sesame_character', ?, ?, ?, null)
            """, (system, key, character))
        self.assertEqual(db.execute(lookup).fetchall(), [(1, "expected")])


if __name__ == "__main__":
    unittest.main()
