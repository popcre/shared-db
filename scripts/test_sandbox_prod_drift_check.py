import sys, unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
import sandbox_prod_drift_check as d


def snap(**kw):
    s = {k: {} for k in d.QUERIES}
    s.update(kw)
    return s


class Drift(unittest.TestCase):
    def test_equal_is_clean(self):
        a = snap(relation={"plm.x": "r"})
        self.assertEqual(d.compare(a, a, {}), {})

    def test_missing_and_changed_reported_sandbox_only_ignored(self):
        prod = snap(relation={"plm.x": "r", "plm.y": "r"}, function={"plm.f()": "h1"})
        sb = snap(relation={"plm.x": "r", "plm.only_sb": "r"}, function={"plm.f()": "h2"})
        out = d.compare(prod, sb, {})
        self.assertEqual(out, {"missing relation": ["plm.y"], "changed function": ["plm.f()"]})

    def test_allowlist_schema_and_pattern(self):
        prod = snap(relation={"dam.a": "r", "plm.keep": "r", "plm.skip_me": "r"})
        out = d.compare(prod, snap(), {"ignore_schemas": ["dam"], "ignore_patterns": ["relation:plm.skip_*"]})
        self.assertEqual(out, {"missing relation": ["plm.keep"]})

    def test_temp_schemas_are_not_structure(self):
        prod = snap(relation={"pg_temp_28.cases": "r", "plm.keep": "r"}, function={"pg_toast_temp_3.f()": "h"})
        self.assertEqual(d.compare(prod, snap(), {}), {"missing relation": ["plm.keep"]})

    def test_dflow_prod_maps_to_sandbox_dflow(self):
        self.assertTrue(d.same_definition('FOREIGN KEY (x) REFERENCES dflow_prod.users(id)', 'FOREIGN KEY (x) REFERENCES dflow.users(id)'))
        self.assertFalse(d.same_definition('FOREIGN KEY (x) REFERENCES dflow_prod.users(id)', 'FOREIGN KEY (x) REFERENCES app.users(id)'))

    def test_excluded_role_policy(self):
        self.assertTrue(d.excluded_role_policy('policy', 'SELECT/{designflow_hts_alsand_runtime}/true/'))
        self.assertFalse(d.excluded_role_policy('policy', 'SELECT/{authenticated,designflow_hts_alsand_runtime}/true/'))
        self.assertFalse(d.excluded_role_policy('index', 'x'))

    def test_function_extension_membership_is_scoped_to_pg_proc(self):
        query = d.QUERIES["function"]
        self.assertIn("d.classid='pg_catalog.pg_proc'::regclass", query)
        self.assertIn("d.objid=p.oid and d.objsubid=0 and d.deptype='e'", query)

    def test_ci_snapshot_scope_redacts_definitions_and_catches_extra_objects(self):
        baseline = """
            CREATE TABLE IF NOT EXISTS public.legacy(id int);
            CREATE TABLE IF NOT EXISTS public.retired(id int);
            CREATE VIEW public.v AS SELECT 1;
            CREATE FUNCTION public.parser(arg uuid) RETURNS int AS $$ select 1 $$ LANGUAGE sql;
        """
        scope = d.baseline_scope(baseline)
        self.assertEqual(scope, ({"public.legacy", "public.retired", "public.v"},
                                 {"public.parser(uuid)"}))
        ci = d.ci_fingerprint(snap(
            relation={"public.legacy": "r", "public.retired": "r", "public.unrelated": "r"},
            column={"public.legacy.id": "integer", "public.unrelated.id": "integer"},
            function={"public.parser(arg uuid)": "old", "public.parser(arg text)": "other overload"},
        ), scope)
        prod = d.ci_fingerprint(snap(
            relation={"public.legacy": "r", "public.v": "v"},
            column={"public.legacy.id": "integer"},
            function={"public.parser(arg uuid)": "new"},
        ), scope)
        self.assertEqual(ci["column"], {"public.legacy.id": d.sha(b"integer")})
        self.assertNotIn("old", ci["function"].values())
        self.assertEqual(d.ci_comparison(prod, ci), {
            "missing relation": ["public.v"],
            "changed function": ["public.parser(arg uuid)"],
            "extra relation": ["public.retired"],
        })

    def test_render(self):
        self.assertIn("No drift", d.render({}))
        self.assertIn("missing relation: 1", d.render({"missing relation": ["plm.y"]}))


if __name__ == "__main__":
    unittest.main()
