"""Check the Q209 safeguards before the first permanent deletion."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
SQL = (ROOT / 'supabase/migrations/20261231213013_dflow_prod_remove_test_records_q209.sql').read_text()
GUARDS = SQL.split('delete from', 1)[0]


class FactoryCleanupTests(unittest.TestCase):
    def test_factory_references_under_lock(self):
        locks, checks = GUARDS.split('with rows(tab, r) as')
        self.assertIn('dflow_prod.vendor, dflow_prod."Factory"', locks)
        self.assertIn('dflow_prod."vendorGroup" in share mode', locks)
        checks = checks.split('a record is now used')[0]
        self.assertIn('from dflow_prod.vendor t where t.factory_id_fk = 67 and t.vendor_id is distinct from 176', checks)
        self.assertIn('from dflow_prod."vendorGroup" t where 67 = any(t.factory_ids)', checks)

    def test_each_referencing_table_locked_before_count(self):
        loop = GUARDS.split('from pg_catalog.pg_constraint k', 1)[1].split('end loop;', 1)[0]
        self.assertLess(loop.index("execute format('lock table %s in share mode', r.tab)"),
                        loop.index("execute format('with gone as"))


if __name__ == '__main__':
    unittest.main()
