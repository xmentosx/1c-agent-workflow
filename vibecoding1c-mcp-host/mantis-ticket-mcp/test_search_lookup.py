"""Native SQL identity/snapshot regressions for cold concurrent readers."""
import sqlite3
import tempfile
import threading
import time
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch

from mantis_index import Index
from mantis_state import SearchReader, State
from test_index import FakeApi, ticket


class SearchLookupTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='lookup Пробел ')
        self.root = Path(self.temp.name)
        self.state = State(self.root / 'state', self.root / 'files')
        self.api = FakeApi()
        self.index = Index(self.state, self.api)
        self.index.catalogs()

    def tearDown(self):
        self.state.close()
        self.temp.cleanup()

    def reopen(self):
        self.state.close()
        self.state = State(self.root / 'state', self.root / 'files')
        self.index = Index(self.state, self.api)

    def assert_lookup_active(self):
        with SearchReader(self.state) as reader:
            reader.prepare_fts_lookup()
            self.assertIsNotNone(reader._fts_lookup)
            reader.begin_snapshot()
            rows = reader.all('SELECT rowid,id FROM search_text ORDER BY rowid')
            self.assertEqual(reader.fts_ids([r['rowid'] for r in rows]), tuple(r['id'] for r in rows))

    def test_detached_lookup_is_readonly_and_closed_with_reader(self):
        self.state.put_issue(ticket(text='lookupword'))
        with SearchReader(self.state) as reader:
            reader.prepare_fts_lookup()
            lookup = reader._fts_lookup
            self.assertIsNotNone(lookup)
            with self.assertRaises(sqlite3.OperationalError):
                lookup.connection.execute('DELETE FROM mantis_search_rowids')
            reader.begin_snapshot()
            rows = reader.all('SELECT rowid,id FROM search_text ORDER BY rowid')
            self.assertEqual(reader.fts_ids([r['rowid'] for r in rows]), tuple(r['id'] for r in rows))
        with self.assertRaises(sqlite3.ProgrammingError):
            lookup.connection.execute('SELECT 1')

    def test_busy_writer_clones_valid_snapshot_without_writer_sql_or_wait(self):
        self.state.put_issue(ticket(text='lookupword'))
        self.assert_lookup_active()
        held, release = threading.Event(), threading.Event()
        def writer():
            with self.state.lock:
                held.set()
                release.wait(3)
        thread = threading.Thread(target=writer)
        thread.start()
        self.assertTrue(held.wait(1))
        connection = self.state.db
        class NoWriterSql:
            @property
            def total_changes(proxy):
                return connection.total_changes
            def execute(proxy, *args):
                raise AssertionError('Busy serving must not query the writer connection')
        try:
            self.state.db = NoWriterSql()
            started = time.monotonic()
            with SearchReader(self.state) as reader:
                reader.prepare_fts_lookup()
                self.assertIsNotNone(reader._fts_lookup)
                self.assertLess(time.monotonic() - started, .25)
                reader.begin_snapshot()
                rows = reader.all('SELECT rowid,id FROM search_text ORDER BY rowid')
                self.assertEqual(reader.fts_ids([r['rowid'] for r in rows]), tuple(r['id'] for r in rows))
                with self.assertRaises(sqlite3.OperationalError):
                    reader._fts_lookup.connection.execute('DELETE FROM mantis_search_rowids')
        finally:
            self.state.db = connection
            release.set()
            thread.join(2)
        self.assertFalse(thread.is_alive())

    def test_busy_writer_source_move_cannot_reuse_cached_snapshot(self):
        self.state.put_issue(ticket(text='oldword'))
        self.assert_lookup_active()
        held, release = threading.Event(), threading.Event()
        def writer():
            with self.state.lock:
                self.state.put_issue(ticket(text='newword'))
                held.set()
                release.wait(3)
        thread = threading.Thread(target=writer)
        thread.start()
        self.assertTrue(held.wait(1))
        try:
            with SearchReader(self.state) as reader:
                reader.prepare_fts_lookup()
                self.assertIsNone(reader._fts_lookup)
                reader.begin_snapshot()
                rows = reader.all("SELECT rowid,id FROM search_text WHERE search_text MATCH 'newword'")
                self.assertTrue(rows)
                self.assertEqual(reader.native_fts_ids([r['rowid'] for r in rows]), tuple(r['id'] for r in rows))
        finally:
            release.set()
            thread.join(2)
        self.assertFalse(thread.is_alive())
        self.assert_lookup_active()

    def test_raw_cursor_write_inside_owned_audit_gap_revokes_cached_identity(self):
        self.state.put_issue(ticket(1, text='oldword'))
        self.state.put_issue(ticket(2, text='otherword'))
        self.assert_lookup_active()
        row = self.state.one("SELECT rowid,id FROM search_text WHERE search_text MATCH 'oldword'")
        replacement = self.state.one('SELECT id FROM fragments WHERE issue_id=2 ORDER BY rowid LIMIT 1')['id']
        self.assert_lookup_active()
        connection = self.state.db
        mutated, release = threading.Event(), threading.Event()
        class AuditGap:
            def __getattr__(proxy, name):
                return getattr(connection, name)
            def execute(proxy, sql, args=()):
                if sql.startswith('INSERT INTO audit'):
                    def raw():
                        connection.cursor().execute('UPDATE search_text SET id=?,text=? WHERE rowid=?',
                                                    (replacement, 'replacementword', row['rowid']))
                    thread = threading.Thread(target=raw)
                    thread.start()
                    thread.join(1)
                    if thread.is_alive():
                        raise AssertionError('Raw mutation did not complete in the controlled audit gap')
                    mutated.set()
                    release.wait(3)
                return connection.execute(sql, args)
        self.state.db = AuditGap()
        thread = threading.Thread(target=lambda: self.state.audit('test', 'audit-gap', '', 'succeeded'))
        thread.start()
        try:
            self.assertTrue(mutated.wait(2))
            with SearchReader(self.state) as reader:
                reader.prepare_fts_lookup()
                reader.begin_snapshot()
                self.assertIsNone(reader.fts_ids([row['rowid']]),
                                  'An owned audit must not attest another thread\'s raw FTS write')
                self.assertEqual(reader.native_fts_ids([row['rowid']]), (replacement,))
        finally:
            release.set()
            thread.join(2)
            self.state.db = connection
        self.assertFalse(thread.is_alive())
        self.assertIsNone(self.state.search_lookup_snapshot(),
                          'Audit counter publication must not hide the preceding unowned write')

    def test_source_move_after_backup_never_substitutes_stale_ids(self):
        self.state.put_issue(ticket(text='oldword'))
        with SearchReader(self.state) as reader:
            reader.prepare_fts_lookup()
            self.assertIsNotNone(reader._fts_lookup)
            self.state.put_issue(ticket(text='newword'))
            reader.begin_snapshot()
            rows = reader.all("SELECT rowid FROM search_text WHERE search_text MATCH 'newword'")
            self.assertTrue(rows)
            self.assertIsNone(reader.fts_ids([r['rowid'] for r in rows]))
        self.assertEqual([r['id'] for r in self.index.search('newword', semantic=False)['issues']], [1])
        self.assert_lookup_active()

    def test_raw_rowid_reuse_run_and_connection_cannot_authorize_cached_identity(self):
        for mode in ('run', 'connection', 'cursor', 'returned_cursor', 'many', 'script', 'custom_cursor'):
            with self.subTest(raw_connection=mode):
                word = 'oldword' + mode.replace('_', '')
                self.state.put_issue(ticket(1, text=word))
                self.state.put_issue(ticket(2, text='otherword'))
                row = self.state.one('SELECT rowid,id FROM search_text WHERE search_text MATCH ?', (word,))
                key2 = self.state.one('SELECT id FROM fragments WHERE issue_id=2 ORDER BY rowid LIMIT 1')['id']
                with SearchReader(self.state) as reader:
                    reader.prepare_fts_lookup()
                    self.assertIsNotNone(reader._fts_lookup)
                    sql = 'UPDATE search_text SET id=?,text=? WHERE rowid=?'
                    args = (key2, 'replacementword', row['rowid'])
                    if mode == 'run':
                        self.state.run(sql, args)
                    elif mode == 'connection':
                        self.state.db.execute(sql, args)
                    elif mode == 'cursor':
                        self.state.db.cursor().execute(sql, args)
                    elif mode == 'returned_cursor':
                        self.state.db.execute('SELECT 1').execute(sql, args)
                    elif mode == 'many':
                        self.state.db.executemany(sql, [args])
                    elif mode == 'script':
                        quote = lambda value: "'" + value.replace("'", "''") + "'"
                        self.state.db.executescript('UPDATE search_text SET id=' + quote(key2) +
                            ",text='replacementword' WHERE rowid=" + str(row['rowid']) + ';')
                    else:
                        self.state.db.cursor(factory=sqlite3.Cursor).execute(sql, args)
                    reader.begin_snapshot()
                    self.assertIsNone(reader.fts_ids([row['rowid']]))
                    self.assertEqual(reader.one('SELECT id FROM search_text WHERE rowid=?', (row['rowid'],))['id'], key2)
                    self.assertEqual(reader.native_fts_ids([row['rowid']]), (key2,),
                                     "Fallback must read actual FTS, never the rejected cached identity")
                # A later owned audit cannot attest the preceding raw write.
                self.state.audit('test', 'after-raw', '', 'succeeded')
                self.assertIsNone(self.state.search_lookup_snapshot())
                self.reopen()
                self.assert_lookup_active()

    def test_snapshot_from_another_state_owner_is_rejected(self):
        self.state.put_issue(ticket(text='lookupword'))
        other = State(self.root / 'other', self.root / 'other-files')
        try:
            other.put_issue(ticket(2, text='otherword'))
            with SearchReader(self.state) as reader:
                reader._fts_lookup = other.search_lookup_snapshot()
                self.assertIsNotNone(reader._fts_lookup)
                reader.begin_snapshot()
                rows = reader.all('SELECT rowid FROM search_text')
                self.assertIsNone(reader.fts_ids([r['rowid'] for r in rows]))
        finally:
            other.close()

    def test_private_temp_hint_change_never_attests_a_different_id(self):
        self.state.put_issue(ticket(1, text='firstword'))
        self.state.put_issue(ticket(2, text='secondword'))
        row = self.state.one("SELECT rowid,id FROM search_text WHERE search_text MATCH 'firstword'")
        other = self.state.one('SELECT id FROM fragments WHERE issue_id=2 ORDER BY rowid LIMIT 1')['id']
        with SearchReader(self.state) as reader:
            reader.prepare_fts_lookup()
            self.assertIsNotNone(reader._fts_lookup)
            self.state.run('UPDATE temp.mantis_search_rowids SET fragment_id=? WHERE fts_rowid=?', (other, row['rowid']))
            reader.begin_snapshot()
            self.assertIsNone(reader.fts_ids([row['rowid']]))
            self.assertEqual(reader.one('SELECT id FROM search_text WHERE rowid=?', (row['rowid'],))['id'], row['id'])
        self.reopen()
        self.assert_lookup_active()

    def test_schema_move_after_backup_uses_native_read_until_reopen(self):
        self.state.put_issue(ticket(text='lookupword'))
        with SearchReader(self.state) as reader:
            reader.prepare_fts_lookup()
            self.assertIsNotNone(reader._fts_lookup)
            self.state.run('CREATE INDEX private_extra ON issues(project_id)')
            reader.begin_snapshot()
            rows = reader.all('SELECT rowid FROM search_text')
            self.assertIsNone(reader.fts_ids([r['rowid'] for r in rows]))
        self.assertIsNone(self.state.search_lookup_snapshot())
        self.reopen()
        self.assert_lookup_active()

    def test_unknown_legacy_trigger_preserves_native_serving(self):
        self.state.put_issue(ticket(text='lookupword'))
        self.state.run("CREATE TRIGGER private_touch AFTER UPDATE ON issues BEGIN UPDATE meta SET value=value WHERE key='revision'; END")
        self.reopen()
        self.assertIsNone(self.state.search_lookup_snapshot())
        reply = self.index.search('lookupword', semantic=False)
        self.assertTrue(reply['ok'])
        self.assertEqual([r['id'] for r in reply['issues']], [1])

    def test_canonical_changes_audits_and_vector_publication_keep_lookup_usable(self):
        self.state.put_issue(ticket(1, text='firstword'))
        self.state.put_issue(ticket(2, text='secondword'))
        self.assert_lookup_active()
        self.state.audit('test', 'read', '', 'succeeded')
        self.state.put_catalog('tags', [])
        self.state.put_issue(ticket(1, text='firstword'))
        self.assert_lookup_active()
        self.state.put_issue(ticket(1, text='changedword'))
        with self.state.transaction():
            self.state.run("UPDATE fragments SET vector_id='ready',vector_version=version WHERE issue_id=2")
            self.state.changed(source=False)
        self.assert_lookup_active()
        self.state.purge_issue(1)
        self.assert_lookup_active()

    def test_sqlite_full_restores_main_and_temp_without_poisoning_owned_lookup(self):
        self.state.put_issue(ticket(text='originalword'))
        before = self.state.all('SELECT rowid,id,text FROM search_text ORDER BY rowid')
        temp_before = self.state.all('SELECT * FROM temp.mantis_search_rowids ORDER BY fts_rowid')
        pages = self.state.db.execute('PRAGMA page_count').fetchone()[0]
        self.state.db.execute(f'PRAGMA max_page_count={pages}')
        try:
            with self.assertRaises(sqlite3.OperationalError) as error:
                with self.state.transaction():
                    self.state._insert_search_row('rolled-back-id', 'unpublishedword')
                    self.state.run("INSERT INTO meta VALUES('full-fault',zeroblob(1048576))")
            self.assertEqual(error.exception.sqlite_errorcode, sqlite3.SQLITE_FULL)
        finally:
            self.state.db.execute('PRAGMA max_page_count=1000000')
        self.assertFalse(self.state.db.in_transaction)
        self.assertEqual(self.state.all('SELECT rowid,id,text FROM search_text ORDER BY rowid'), before)
        self.assertEqual(self.state.all('SELECT * FROM temp.mantis_search_rowids ORDER BY fts_rowid'), temp_before)
        self.assert_lookup_active()

    def test_lookup_does_not_take_writer_lock_while_read_snapshot_blocks_commit(self):
        self.state.put_issue(ticket(text='lookupword'))
        begun, writer_holds = threading.Event(), threading.Event()
        def read():
            with SearchReader(self.state) as reader:
                reader.prepare_fts_lookup()
                self.assertIsNotNone(reader._fts_lookup)
                reader.begin_snapshot()
                rows = reader.all('SELECT rowid,id FROM search_text')
                begun.set()
                self.assertTrue(writer_holds.wait(5))
                started = time.monotonic()
                self.assertEqual(reader.fts_ids([r['rowid'] for r in rows]), tuple(r['id'] for r in rows))
                self.assertLess(time.monotonic() - started, 2)
        def write():
            self.assertTrue(begun.wait(5))
            with self.state.transaction():
                self.state.run("UPDATE meta SET value=value WHERE key='revision'")
                writer_holds.set()
        with ThreadPoolExecutor(max_workers=2) as pool:
            a, b = pool.submit(read), pool.submit(write)
            a.result(timeout=15)
            b.result(timeout=15)
        self.state.audit('test', 'after-commit', '', 'succeeded')
        self.assert_lookup_active()

    def test_legacy_sparse_duplicate_and_integer_ids_keep_native_types_and_scope(self):
        self.state.put_issue(ticket(text='ordinaryword'))
        row = self.state.one('SELECT * FROM fragments ORDER BY rowid LIMIT 1')
        row.update(id='701', text='legacyword', folded='legacyword')
        columns = list(row)
        self.state.run('INSERT INTO fragments(' + ','.join(columns) + ') VALUES(' + ','.join('?' for _ in columns) + ')', tuple(row[c] for c in columns))
        self.state.run('INSERT INTO search_text(rowid,id,text) VALUES(?,?,?)', (9000000001, 701, 'legacyword'))
        self.state.run('INSERT INTO search_text(rowid,id,text) VALUES(?,?,?)', (9000000002, '701', 'legacyword'))
        self.reopen()
        # Native FTS's rank plan has legacy non-TEXT identity behavior that is
        # not equivalent to the optimized plan. Preserve that original path;
        # never normalize its types or weaken the complete-window oracle below.
        self.assertIsNone(self.state.search_lookup_snapshot())
        for scope in (None, (1,)):
            index = Index(self.state, self.api)
            result = index.search('legacyword', semantic=False, filters={} if scope is None else {'project_ids': list(scope)})
            self.assertTrue(result['ok'])
            actual = next(iter(index.text_cache.values.values()))[0]
            if scope is None:
                oracle = self.state.all("SELECT id FROM search_text WHERE search_text MATCH 'legacyword' ORDER BY rank LIMIT 10000")
            else:
                oracle = self.state.all("SELECT search_text.id FROM search_text JOIN fragments f ON f.id=search_text.id JOIN issues i ON i.id=f.issue_id WHERE search_text MATCH 'legacyword' AND i.project_id=1 ORDER BY rank LIMIT 10000")
            expected = tuple(r['id'] for r in oracle)
            self.assertEqual(actual, expected, scope)
            self.assertEqual([type(v) for v in actual], [type(v) for v in expected])

    def test_compatible_partial_index_preserves_old_exact_id_match_order(self):
        issue = ticket(text='descriptionword')
        issue['notes'] = [{'id': number, 'text': 'commentword'} for number in (31, 7, 19)]
        self.state.put_issue(issue)
        expected = self.state.all('SELECT f.id FROM fragments f JOIN issues i ON i.id=f.issue_id WHERE f.issue_id=1 ORDER BY f.rowid')
        old_query = self.state.all('SELECT f.id FROM fragments f JOIN issues i ON i.id=f.issue_id WHERE f.issue_id=1')
        self.assertEqual(old_query, expected)
        self.assertEqual(self.state.db.execute('PRAGMA user_version').fetchone()[0], 1)
        self.assertEqual(self.state.db.execute('PRAGMA journal_mode').fetchone()[0], 'delete')

    def test_warm_query_does_not_copy_the_lookup_again(self):
        self.state.put_issue(ticket(text='lookupword'))
        with patch.object(self.state, 'search_lookup_snapshot', wraps=self.state.search_lookup_snapshot) as snapshots:
            first = self.index.search('lookupword', semantic=False)
            self.assertEqual(snapshots.call_count, 1)
            second = self.index.search('lookupword', semantic=False)
            self.assertEqual(snapshots.call_count, 1)
        self.assertEqual(first['issues'], second['issues'])

    def test_full_native_window_over_10000_and_custom_rank_survive_fast_lookup(self):
        self.api.project_list.append({'id': 2})
        self.index.catalogs()
        for number in range(1, 801):
            issue = ticket(number, project=1 + number % 2, text='lookupword ' * (1 + number % 5))
            issue['notes'] = [{'id': number * 100 + n, 'text': 'lookupword ' * (1 + n % 7)} for n in range(16)]
            self.state.put_issue(issue)
        self.assertGreater(self.state.one("SELECT COUNT(*) AS n FROM search_text WHERE search_text MATCH 'lookupword'")['n'], 10000)
        for custom in (False, True):
            if custom:
                self.state.run("INSERT INTO search_text(search_text,rank) VALUES('rank','bm25(0.0,7.0)')")
                self.reopen()
            for scope in (None, (1,), (1, 2)):
                index = Index(self.state, self.api)
                used = []
                resolve = SearchReader.fts_ids
                def observe(reader, ids):
                    answer = resolve(reader, ids)
                    used.append(answer is not None)
                    return answer
                with patch.object(SearchReader, 'fts_ids', observe):
                    reply = index.search('lookupword', semantic=False, filters={} if scope is None else {'project_ids': list(scope)})
                self.assertTrue(reply['ok'])
                self.assertTrue(used and all(used))
                actual = next(iter(index.text_cache.values.values()))[0]
                if scope is None:
                    oracle = self.state.all("SELECT id FROM search_text WHERE search_text MATCH 'lookupword' ORDER BY rank LIMIT 10000")
                else:
                    marks = ','.join('?' for _ in scope)
                    oracle = self.state.all("SELECT search_text.id FROM search_text JOIN fragments f ON f.id=search_text.id JOIN issues i ON i.id=f.issue_id WHERE search_text MATCH 'lookupword' AND i.project_id IN (" + marks + ') ORDER BY rank LIMIT 10000', scope)
                self.assertEqual(actual, tuple(r['id'] for r in oracle))
                # Publication can briefly hold the writer lock. Exercise the
                # authoritative fallback with the SAME data/rank/scope/window.
                fallback = Index(self.state, self.api)
                with patch.object(self.state, 'search_lookup_snapshot', return_value=None):
                    reply = fallback.search('lookupword', semantic=False,
                        filters={} if scope is None else {'project_ids': list(scope)})
                self.assertTrue(reply['ok'])
                self.assertEqual(next(iter(fallback.text_cache.values.values()))[0], tuple(r['id'] for r in oracle))
                if scope is None or len(scope) == 2:
                    self.assertEqual(len(actual), 10000)


if __name__ == '__main__':
    unittest.main()
