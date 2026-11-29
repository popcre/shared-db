"""Offline regression tests for the portable parts of the catalog migration."""
import hashlib
import re
import sqlite3
import unittest
from pathlib import Path

SQL = (Path(__file__).resolve().parents[1] / 'supabase/migrations' /
       '20261225151500_popsg_no_scrape_catalog_links.sql').read_text()


class CatalogLinks(unittest.TestCase):
    def test_folder_key_fixture(self):
        # The database runs this vector through its own normalizer on every load.
        expression = "md5(pl.lic || '|' || core.normalize_popsg_property_observation(f.property_folder))"
        self.assertIn(expression, SQL)
        expected = hashlib.md5(b'QA|demo folder one').hexdigest()
        self.assertIn(expression.replace('pl.lic', "'QA'").replace(
            'f.property_folder', "' DemoFolder_One '") + " <> '" + expected + "'", SQL)

    def test_replay_pending_insert(self):
        db = sqlite3.connect(':memory:')
        db.executescript("""
            attach ':memory:' as dam;
            attach ':memory:' as pg_temp;
            create table pg_temp.dec(licensor_id, raw, disposition, property_id, files);
            create table dam.popsg_property_resolution(
                licensor_id, raw_observed_value, disposition, property_id, occurrence_count,
                evidence_batch_id, evidence_batch_sha256, review_notes, decision_state,
                proposed_by, normalized_observed_value as (lower(raw_observed_value)));
            insert into pg_temp.dec values (1,'Demo','alias_existing',10,2);
        """)
        insert = re.search(r'insert into dam\.popsg_property_resolution\b[^;]+;', SQL).group()
        insert = insert.replace('core.normalize_popsg_property_observation', 'lower')
        insert = re.sub(r'\bv_(batch|sha|issue|actor)\b', r':\1', insert)
        args = dict(batch='batch', sha='digest', issue='issue', actor='migration')
        for _ in range(2):
            db.execute(insert, args)
        self.assertEqual(db.execute('select decision_state, property_id from '
                                    'dam.popsg_property_resolution').fetchall(), [('pending', 10)])
        db.execute("update dam.popsg_property_resolution set decision_state='rejected'")
        db.execute(insert, args)
        self.assertEqual(db.execute('select decision_state from dam.popsg_property_resolution')
                         .fetchall(), [('rejected',)])
        db.close()


if __name__ == '__main__':
    unittest.main()
