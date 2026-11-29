"""Opt-in sealed-corpus HTTP acceptance. Never loads production credentials.

Run ONLY in the admitted private fixture with /clone and /proof. This module is
not part of the fast unit suite; the Windows owner seals/copies/verifies data.
"""
import asyncio
import copy
import hashlib
import http.client
import json
import threading
import time
import uuid
from array import array
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from fastmcp import Client, FastMCP
from mantis_api import ApiError
from mantis_index import Embeddings, Index, Vectors
from mantis_runtime import Runtime
from mantis_state import State, encode
from mantis_write import Writer
from test_index import FakeApi, ticket
from test_zvec import pump

ROOT, PROOF = Path('/clone'), Path('/proof')
FIRST, SECOND, EDITED = 900000001, 900000002, 900000003
PHASES = {'building', 'indexing', 'verifying', 'catching_up', 'publishing', 'retiring'}


class Provider(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    requests = []
    slow_done = False
    guard = threading.Lock()

    def log_message(self, *args):
        pass

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        assert self.path == '/api/v1/embeddings'
        assert body['model'] == 'qwen/qwen3-embedding-8b' and body['dimensions'] == 4096
        with self.guard:
            slow = not self.slow_done and any('slow-boundary-fixture' in text for text in body['input'])
            if slow:
                type(self).slow_done = True
            type(self).requests.append({'count': len(body['input']), 'slow': slow, 'at': time.time()})
        if slow:
            time.sleep(39)
        data = encode({'data': [{'index': n, 'embedding': [1.0] + [0.0] * 4095}
                               for n in range(len(body['input']))], 'usage': {'cost': 0.000001}}).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def vector_hash(vectors, ids):
    result = hashlib.sha256()
    with vectors._lease() as handle:
        for start in range(0, len(ids), 512):
            keys = ids[start:start + 512]
            with vectors._operation(handle) as collection:
                docs = collection.fetch(keys)
            assert len(docs) == len(keys)
            for key in keys:
                payload = array('f', docs[key].vector('embedding')).tobytes()
                result.update(key.encode() + b'\0' + payload)
    return result.hexdigest()


def table_hash(state, table, where='1=1'):
    h = hashlib.sha256()
    for row in state.db.execute('SELECT * FROM ' + table + ' WHERE ' + where + ' ORDER BY 1'):
        h.update(json.dumps(list(row), ensure_ascii=True, default=lambda b: hashlib.sha256(b).hexdigest()).encode())
    return h.hexdigest()


def files_hash(root):
    return {p.relative_to(root).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in root.rglob('*') if p.is_file()}


async def main(expected_ready=240728, cold_lexical_queries=(), cold_lexical_requests=()):
    state = State(ROOT, ROOT / 'attachments')
    vectors = Vectors(state)
    ready = sorted(r['vector_id'] for r in state.all(
        "SELECT vector_id FROM fragments WHERE vector_id<>'' AND vector_version=version"))
    assert len(ready) == expected_ready and len(set(ready)) == expected_ready
    baseline_projects = state.one('SELECT COUNT(*) AS n FROM projects')['n']
    assert baseline_projects == 30
    assert not state.all('SELECT id FROM vector_deletes')
    assert not state.all('SELECT fragment_id FROM embedding_spool')
    source_hashes = {t: table_hash(state, t) for t in ('issues', 'fragments', 'projects', 'operations', 'delta_progress')}
    old_charges = {r['id']: r for r in state.all('SELECT * FROM charges')}
    old_generations = {p.name for p in vectors.root.iterdir()}
    payload_before = await asyncio.to_thread(vector_hash, vectors, ready)
    protected = uuid.uuid4().hex
    state.run('INSERT INTO meta VALUES(?,?)', ('vector_build_' + protected, 'unpublished'))
    retained = vectors._create(vectors.root / protected)
    assert retained.upsert([vectors.z.Doc(id='protected-native-evidence', vectors={'embedding': [1.0] + [0.0] * 4095})])[0].ok()
    retained.flush(); retained.close()
    protected_hashes = files_hash(vectors.root / protected)
    provider = ThreadingHTTPServer(('127.0.0.1', 18007), Provider)
    provider_thread = threading.Thread(target=provider.serve_forever, daemon=True); provider_thread.start()
    profile = json.loads((PROOF / 'profile.json').read_text('utf-8'))
    embeddings = Embeddings(state, 'fixture-only', cap=profile['cap'], timeout=profile['timeout'],
        connection_factory=lambda: http.client.HTTPConnection('127.0.0.1', 18007, timeout=5))
    api = FakeApi()
    api.items = {i: ticket(i, text='nonblockingsentinel fixture corpus') for i in (FIRST, SECOND, EDITED)}
    index = Index(state, api, vectors, embeddings)
    for issue in api.items:
        index.refresh(issue)
    pump(index, flush=True)
    runtime = Runtime.__new__(Runtime); runtime.index = index; runtime.error = ''; runtime.writer = Writer(index, False)
    mcp = FastMCP('isolated-full-maintenance-http'); runtime.register(mcp)
    server_task = asyncio.create_task(mcp.run_async(transport='http', host='127.0.0.1', port=18006,
        stateless_http=True, show_banner=False, log_level='warning'))
    await asyncio.sleep(1)
    started = time.monotonic()
    samples, phases, revoke_events, physical = [], [], [], []
    loop = asyncio.get_running_loop()
    stage_queue = asyncio.Queue()
    cycle = [0]
    observed = set()
    update = state.maintenance_update
    def temporary_bytes():
        with state.lock:
            return state.db.execute('PRAGMA temp.page_count').fetchone()[0] * state.db.execute('PRAGMA temp.page_size').fetchone()[0]
    def stage(**values):
        result = update(**values)
        phase = values.get('phase')
        key = (cycle[0], phase)
        if phase in PHASES and key not in observed:
            observed.add(key)
            release = threading.Event()
            event = {'cycle': cycle[0], 'phase': phase, 'at': time.time(),
                     'monotonic': time.monotonic(), 'temporary_lookup_bytes': temporary_bytes(), 'release': release}
            (PROOF / 'stage.json').write_text(json.dumps({k:v for k,v in event.items() if k!='release'}), encoding='utf-8')
            loop.call_soon_threadsafe(stage_queue.put_nowait, event)
            if not release.wait(120):
                raise TimeoutError('Full-corpus phase barrier watchdog; retain evidence')
        return result
    state.maintenance_update = stage
    pending_deletes = set()
    pool = ThreadPoolExecutor(max_workers=1)
    pulses_stop = asyncio.Event()
    failures = []

    async def request(client, kind, phase, n, query=None, extra=None):
        args = {'actor': 'full acceptance'}
        if kind != 'status':
            args.update(query='nonblockingsentinel' if query is None else query, semantic=kind == 'semantic')
            if extra:
                assert set(extra) <= {'filters', 'mode', 'sort_by', 'limit', 'cursor', 'similar_to'}
                args.update(extra)
        begin = time.monotonic()
        error = None
        try:
            response = await client.call_tool('index_control' if kind == 'status' else 'search_tickets', args)
            content = response.structured_content
            is_error = response.is_error
        except Exception as exc:
            # Keep the original failed request as a failed sample. Continue
            # observing native phases so a ToolError cannot silently remove
            # the continuous SLA workload from the rest of the full run.
            error = type(exc).__name__ + ': ' + str(exc)[:180]
            content, is_error = {}, True
        elapsed = time.monotonic() - begin
        row = {'cycle': cycle[0], 'phase': phase, 'kind': kind, 'number': n, 'seconds': elapsed,
               'request': {k:v for k,v in args.items() if k != 'actor'},
               'begin': begin, 'end': time.monotonic(), 'is_error': is_error, 'tool_exception': error,
               'semantic': content.get('semantic_query'), 'cache': content.get('query_embedding_cache'),
               'ids': [r['id'] for r in content.get('issues', [])], 'timings': content.get('timing_ms')}
        samples.append(row)
        with (PROOF / 'samples.jsonl').open('a', encoding='utf-8') as f:
            f.write(json.dumps(row) + '\n')
        if is_error or elapsed > (50 if kind == 'semantic' else 2):
            failures.append({'type': 'latency_or_error', **row})
        if kind == 'semantic' and (content.get('semantic_query') != 'available' or not row['ids']):
            failures.append({'type': 'semantic_not_accepted', **row})
        if kind != 'status' and content.get('ok') is not True:
            failures.append({'type': 'query_not_ok', **row})
        if FIRST in row['ids'] or (any(e['issue'] == SECOND for e in revoke_events) and SECOND in row['ids']):
            failures.append({'type': 'revoked_source_escaped', **row})
        return content

    def revoke(issue):
        at = time.monotonic()
        del api.items[issue]
        try:
            index.refresh(issue, allow_cache=False)
        except ApiError:
            pass
        else:
            raise AssertionError('The fixture revoke was not confirmed')
        revoke_events.append({'issue': issue, 'at': at, 'confirmed': time.monotonic(), 'utc': state.clock()})

    async def pulses(client):
        count = 0
        while not pulses_stop.is_set():
            for kind in ('status', 'lexical', 'semantic'):
                await request(client, kind, 'native-continuous', count)
                count += 1
            await asyncio.sleep(0.25)

    pulse_task = None
    try:
        async with Client('http://127.0.0.1:18006/mcp', timeout=120) as client:
            tools = await client.list_tools(); assert len(tools) == 5
            # Actual loopback HTTP Embeddings, reserve/settle and cold native
            # query. There are no production tokens or external paid requests.
            await asyncio.to_thread(index.query_vector, 'nonblockingsentinel')
            await asyncio.to_thread(revoke, FIRST)
            await asyncio.sleep(31)  # Actual batching policy, NOT a fake clock.
            pulse_task = asyncio.create_task(pulses(client))
            for number in (1, 2):
                cycle[0] = number
                roots_before = {p.name for p in vectors.root.iterdir()} - {protected}
                build = pool.submit(index.maintenance_once)
                while not build.done() or not stage_queue.empty():
                    try:
                        event = await asyncio.wait_for(stage_queue.get(), 0.1)
                    except asyncio.TimeoutError:
                        continue
                    phase = event['phase']
                    try:
                        if number == 1 and phase == 'indexing':
                            await asyncio.to_thread(revoke, SECOND)
                        # Real API source change during EVERY phase. In pass 1
                        # content versions change; pass 2 changes metadata and
                        # adds paid sources without creating a third GC debt.
                        changed = copy.deepcopy(api.items[EDITED])
                        if number == 1:
                            changed['description'] = 'nonblockingsentinel changed ' + phase
                        changed['status'] = {'id': 90 + len(phases)}
                        api.items[EDITED] = changed
                        fresh = time.monotonic()
                        await asyncio.to_thread(index.refresh, EDITED, False)
                        extra = 900000100 + len(phases)
                        api.items[extra] = ticket(extra, text='nonblockingsentinel newly paid ' + phase)
                        await asyncio.to_thread(index.refresh, extra, False)
                        await asyncio.to_thread(pump, index, 32, True)
                        assert state.one('SELECT 1 FROM issues WHERE id=?', (extra,))
                        visible = await request(client, 'lexical', phase, 'fresh-source', f'#{extra}')
                        assert [r['id'] for r in visible['issues']] == [extra]
                        pending_deletes.update(r['id'] for r in state.all('SELECT id FROM vector_deletes'))
                        for query in cold_lexical_queries:
                            # Extra live-discovered regression. The original
                            # workload below remains intact. Empty only derived
                            # caches inside this private, phase-barrier fixture;
                            # retain native query, full window, rank and audit.
                            for cache in (index.text_cache, index.card_cache):
                                with cache.lock:
                                    cache.values.clear()
                                    cache.bytes = 0
                            await request(client, 'lexical', phase, 'cold-real-corpus', query)
                        for n, case in enumerate(cold_lexical_requests):
                            case = dict(case)
                            query = case.pop('query', None)
                            for cache in (index.text_cache, index.card_cache):
                                with cache.lock:
                                    cache.values.clear()
                                    cache.bytes = 0
                            await request(client, 'lexical', phase, 'cold-additional-' + str(n), query, case)
                        for n in range(5):
                            await request(client, 'status', phase, n)
                            await request(client, 'lexical', phase, n)
                            query = ('nonblockingsentinel' if n % 2 == 0 else
                                     f'cold nonblockingsentinel cycle{number} phase{phase} sample{n}')
                            if number == 1 and phase == 'building' and n == 1:
                                query += ' slow-boundary-fixture'
                            await request(client, 'semantic', phase, n, query)
                        phases.append({k: v for k, v in event.items() if k != 'release'} |
                                      {'finished': time.monotonic(), 'freshness_seconds': time.monotonic() - fresh})
                        (PROOF / 'phases.json').write_text(json.dumps(phases, indent=2), encoding='utf-8')
                        assert time.monotonic() - fresh < 300
                    finally:
                        event['release'].set()
                assert build.result() is True
                current = vectors.generation
                retired = all(not (vectors.root / name).exists() for name in roots_before)
                physical.append({'cycle': number, 'current': current, 'retired_paths': sorted(roots_before),
                                 'paths_absent': retired, 'at': time.monotonic(), 'debt': state.maintenance_status()})
                (PROOF / 'physical.json').write_text(json.dumps(physical, indent=2), encoding='utf-8')
                (PROOF / 'revokes.json').write_text(json.dumps(revoke_events, indent=2), encoding='utf-8')
                assert retired
                if number == 1:
                    assert state.one('SELECT 1 FROM vector_deletes')
                    assert state.maintenance_status()['oldest_at'] is not None
            pulses_stop.set(); await pulse_task; pulse_task = None
            assert not state.all('SELECT id FROM vector_deletes')
            assert not state.all('SELECT issue_id FROM tombstones WHERE cleanup=1')
            assert state.maintenance_status()['oldest_at'] is None
            assert not vectors.existing(list(pending_deletes))
            for event in revoke_events:
                assert time.monotonic() - event['at'] <= 3600
                event['physical_seconds_upper_bound'] = time.monotonic() - event['at']
            assert not failures, str(failures[:3])
        state.maintenance_update = update
        payload_after = await asyncio.to_thread(vector_hash, vectors, ready)
        assert payload_after == payload_before
        assert source_hashes == {t: table_hash(state, t, 'id<900000000' if t == 'issues' else
                                 'issue_id<900000000' if t == 'fragments' else '1=1')
                                 for t in source_hashes}
        assert files_hash(vectors.root / protected) == protected_hashes
        assert state.one('SELECT value FROM meta WHERE key=?', ('vector_build_' + protected,))
        assert all(state.one('SELECT * FROM charges WHERE id=?', (key,)) == value for key, value in old_charges.items())
        assert state.db.execute('PRAGMA quick_check').fetchone()[0] == 'ok'
        audit = state.one("SELECT COUNT(*) AS n FROM audit WHERE actor='full acceptance'")['n']
        assert audit == len(samples)
        generation = vectors.generation
        vectors.close(); state.close()
        state = State(ROOT, ROOT / 'attachments'); vectors = Vectors(state)
        assert vectors.generation == generation
        assert vector_hash(vectors, ready) == payload_before
        assert files_hash(vectors.root / protected) == protected_hashes
        result = {'qualified': True, 'scope': 'private full native HTTP concurrent two-generation acceptance',
                  'baseline_vectors': len(ready), 'baseline_projects': baseline_projects, 'samples': len(samples), 'audit': audit,
                  'max_seconds': {k: max(s['seconds'] for s in samples if s['kind'] == k) for k in ('status','lexical','semantic')},
                  'phases': phases, 'physical': physical, 'revokes': revoke_events,
                  'old_charges_unchanged': True, 'original_sources_unchanged': True,
                  'original_FP32_SHA256': payload_before, 'reopen_preserved': True,
                  'protected_failed_generation': protected, 'protected_files_sha256': protected_hashes,
                  'provider': Provider.requests, 'elapsed': time.monotonic() - started,
                  'temporary_lookup_bytes': max([temporary_bytes()] + [p['temporary_lookup_bytes'] for p in phases]),
                  'generation': generation, 'original_generation_paths': sorted(old_generations)}
        (PROOF / 'qualified.json').write_text(json.dumps(result, indent=2), encoding='utf-8')
        print(json.dumps({k: v for k, v in result.items() if k not in {'phases', 'physical', 'provider'}}), flush=True)
    except BaseException as exc:
        failure = {'qualified': False, 'error_type': type(exc).__name__, 'error': str(exc)[:500],
                   'failures': failures, 'physical': physical, 'revokes': revoke_events,
                   'phases': phases, 'samples': len(samples), 'elapsed': time.monotonic() - started}
        try:
            (PROOF / 'failed.json').write_text(json.dumps(failure, indent=2), encoding='utf-8')
        except OSError:
            pass  # A secondary evidence-write failure cannot replace the original.
        raise
    finally:
        pulses_stop.set()
        # Cancellation never forcibly closes a native lease. A failed fixture
        # keeps its processes/data/receipts; its runner retains them for review.
        if pulse_task:
            await pulse_task
        pool.shutdown(wait=True)
        server_task.cancel()
        try:
            await server_task
        except asyncio.CancelledError:
            pass
        embeddings.close(); provider.shutdown(); provider.server_close()
        vectors.close(); state.close()


if __name__ == '__main__':
    asyncio.run(main())
