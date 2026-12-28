import unittest

from check_ci_baseline_overrides import EXPECTED_FAILURES, baseline_failures, changes, overlaps


def migration(name, sql):
    return [(name, event) for event in changes(sql)]


class BaselineOverrideTests(unittest.TestCase):
    def test_replay_checks_definitions_drops_and_access_independently(self):
        baseline = list(changes("""
            CREATE OR REPLACE FUNCTION public.one(a uuid) RETURNS int AS $$ select 1 $$ LANGUAGE sql;
            CREATE OR REPLACE FUNCTION public.one(a text) RETURNS int AS $$ select 1 $$ LANGUAGE sql;
            CREATE TABLE IF NOT EXISTS public.retired(id int);
            CREATE TABLE IF NOT EXISTS public.settled(id int);
            CREATE TABLE IF NOT EXISTS public.legacy(id int);
            GRANT SELECT ON public.legacy TO anon;
            GRANT EXECUTE ON FUNCTION public.one(a uuid) TO anon;
        """, baseline=True))
        pass1 = migration('01.sql', """
            -- DROP TABLE public.legacy;
            SELECT 'DROP TABLE public.legacy;';
            CREATE OR REPLACE FUNCTION public.one(a uuid) RETURNS int AS $$ select 2 $$ LANGUAGE sql;
            DROP TABLE IF EXISTS public.retired, public.settled;
            REVOKE ALL ON TABLE public.legacy FROM anon;
            REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA public FROM anon;
        """)
        # The pass-2 repair touches only the table it names.
        pass2 = migration('02.sql', 'DROP TABLE public.settled;')
        result = overlaps(baseline, pass1, pass2)
        self.assertEqual(result, {
            ('function', 'public.one(uuid)'): {'01.sql (create)', '01.sql (revoke: execute to anon)'},
            ('table', 'public.retired'): {'01.sql (drop)'},
            ('table', 'public.legacy'): {'01.sql (revoke: select to anon)'},
        })

    def test_older_pass2_replace_cannot_settle_later_pass1_routine(self):
        baseline = list(changes('CREATE OR REPLACE FUNCTION public.one() RETURNS int AS $$ select 1 $$ LANGUAGE sql;'))
        pass1 = migration('02.sql', 'CREATE FUNCTION public.one() RETURNS int AS $$ select 2 $$ LANGUAGE sql;')
        pass2 = migration('01.sql', 'CREATE FUNCTION public.one() RETURNS int AS $$ select 3 $$ LANGUAGE sql;')
        self.assertEqual(set(overlaps(baseline, pass1, pass2)), {('function', 'public.one()')})

    def test_post_replay_drop_settles_table_and_its_access_rules(self):
        baseline = list(changes("""
            CREATE TABLE IF NOT EXISTS public.retired(id int);
            do $bootstrap$ begin create policy "Name With Spaces" on public.retired
              using (true); exception when duplicate_object then null; end $bootstrap$;
            GRANT SELECT ON public.retired TO anon;
        """, baseline=True))
        pass1 = migration('01.sql', 'DROP TABLE IF EXISTS public.retired;')
        self.assertEqual(overlaps(baseline, pass1, []), {('table', 'public.retired'): {'01.sql (drop)'}})
        self.assertEqual(overlaps(baseline, pass1, [], list(changes('DROP TABLE public.retired;'))), {})

    def test_guarded_create_in_pass2_does_not_settle_pass1_drop(self):
        sql = 'CREATE TABLE IF NOT EXISTS public.retired(id int);'
        baseline = list(changes(sql, baseline=True))
        pass1 = migration('01.sql', 'DROP TABLE IF EXISTS public.retired;')
        pass2 = migration('02.sql', sql)
        self.assertEqual(overlaps(baseline, pass1, pass2),
                         {('table', 'public.retired'): {'01.sql (drop)'}})

    def test_exact_expected_errors_survive_line_shifts_but_not_substitution(self):
        sql = """-- an unrelated line
CREATE OR REPLACE FUNCTION public.claim_pdf_backfill_batch()
AS $function$
$function$;
CREATE OR REPLACE FUNCTION public.compute_primary_sort_tier()
AS $function$
$function$;
"""
        error = 'function public.is_style_guide_source_pdf(text, text) does not exist'
        log = f'psql:bootstrap.sql:4: ERROR: {error}\npsql:bootstrap.sql:7: ERROR: {error}\n'
        self.assertEqual(baseline_failures(sql, log), EXPECTED_FAILURES)
        self.assertNotEqual(baseline_failures(sql, log.replace(':7:', ':4:')), EXPECTED_FAILURES)
        self.assertNotEqual(baseline_failures(sql, log.replace(error, 'different error')), EXPECTED_FAILURES)


if __name__ == '__main__':
    unittest.main()
