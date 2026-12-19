#!/usr/bin/env python3
import importlib.util
import json
import tempfile
import threading
import time
import unittest
from argparse import Namespace
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

SCRIPT = Path(__file__).with_name('engine_idle_wait.py')
spec = importlib.util.spec_from_file_location('engine_idle_wait', SCRIPT)
idle = importlib.util.module_from_spec(spec)
spec.loader.exec_module(idle)
idle.WINDOWS_CURL = Path('/nonexistent-windows-curl')

STATE = {
    'running': 0, 'queued': 0, 'in_flight': 0, 'loading': False,
    'broker_queue': 0, 'gpu_queue': 0, 'comfy_running': False, 'comfy_jobs': 0,
    'unsupported': False,
}


class Handler(BaseHTTPRequestHandler):
    role = 'engine'

    def log_message(self, *args):
        pass

    def send_json(self, value, code=200):
        body = json.dumps(value).encode()
        self.send_response(code)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.role == 'engine':
            if STATE['unsupported']:
                self.send_json({'error': 'not found'}, 404)
                return
            if self.path == '/health':
                self.send_json({'loaded': True, 'loading': STATE['loading']})
            elif self.path == '/v1/status':
                self.send_json({
                    'loading': STATE['loading'],
                    'concurrency': {'running': STATE['running'], 'queued': STATE['queued']},
                    'activity': {'in_flight': STATE['in_flight']},
                })
            else:
                self.send_json({'error': 'not found'}, 404)
        elif self.role == 'broker':
            if self.path == '/health':
                self.send_json({
                    'queue_size': STATE['broker_queue'],
                    'gpu_exec_queue_size': STATE['gpu_queue'],
                    'comfy_running': STATE['comfy_running'],
                })
            else:
                self.send_json({'error': 'not found'}, 404)
        else:
            if self.path == '/queue':
                self.send_json({
                    'queue_running': [{'id': i} for i in range(STATE['comfy_jobs'])],
                    'queue_pending': [],
                })
            else:
                self.send_json({'error': 'not found'}, 404)


def make_server(role):
    handler = type(f'{role}Handler', (Handler,), {'role': role})
    server = ThreadingHTTPServer(('127.0.0.1', 0), handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


class IdleWaitTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.engine = make_server('engine')
        cls.broker = make_server('broker')
        cls.comfy = make_server('comfy')
        cls.tmp = tempfile.TemporaryDirectory()
        cls.log = Path(cls.tmp.name) / 'broker.log'
        cls.log.write_text('')

    @classmethod
    def tearDownClass(cls):
        for server in (cls.engine, cls.broker, cls.comfy):
            server.shutdown()
            server.server_close()
        cls.tmp.cleanup()

    def setUp(self):
        STATE.update({
            'running': 0, 'queued': 0, 'in_flight': 0, 'loading': False,
            'broker_queue': 0, 'gpu_queue': 0, 'comfy_running': False, 'comfy_jobs': 0,
            'unsupported': False,
        })
        self.log.write_text('')

    def args(self, **kwargs):
        values = {
            'engine_base': f'http://127.0.0.1:{self.engine.server_port}',
            'broker_base': f'http://127.0.0.1:{self.broker.server_port}',
            'comfy_base': f'http://127.0.0.1:{self.comfy.server_port}',
            'broker_log': str(self.log), 'api_key': None,
            'quiet_seconds': 0.2, 'timeout': 3.0, 'interval': 0.05, 'once': False,
        }
        values.update(kwargs)
        return Namespace(**values)

    def test_idle(self):
        rc, state = idle.wait_for_idle(self.args())
        self.assertEqual(rc, 0)
        self.assertTrue(state['idle'])

    def test_waits_for_engine_to_finish(self):
        STATE.update({'running': 1, 'in_flight': 1})
        threading.Timer(0.3, lambda: STATE.update({'running': 0, 'in_flight': 0})).start()
        started = time.monotonic()
        rc, _ = idle.wait_for_idle(self.args(quiet_seconds=0.2))
        self.assertEqual(rc, 0)
        self.assertGreaterEqual(time.monotonic() - started, 0.45)

    def test_timeout_while_busy(self):
        STATE.update({'running': 1, 'in_flight': 1})
        rc, _ = idle.wait_for_idle(self.args(timeout=0.35, quiet_seconds=0.1))
        self.assertEqual(rc, 3)

    def test_waits_for_broker_queue(self):
        STATE['broker_queue'] = 1
        threading.Timer(0.3, lambda: STATE.update({'broker_queue': 0})).start()
        rc, _ = idle.wait_for_idle(self.args())
        self.assertEqual(rc, 0)

    def test_waits_for_comfy_queue(self):
        STATE.update({'comfy_running': True, 'comfy_jobs': 1})
        def finish():
            STATE.update({'comfy_jobs': 0, 'comfy_running': False})
        threading.Timer(0.3, finish).start()
        rc, _ = idle.wait_for_idle(self.args())
        self.assertEqual(rc, 0)

    def test_unsupported_engine(self):
        STATE['unsupported'] = True
        rc, _ = idle.wait_for_idle(self.args(once=True))
        self.assertEqual(rc, 4)

    def test_unsupported_does_not_fallback_while_broker_busy(self):
        STATE.update({'unsupported': True, 'broker_queue': 1})
        rc, _ = idle.wait_for_idle(self.args(timeout=0.35, quiet_seconds=0.1))
        self.assertEqual(rc, 3)

    def test_strata_metrics_parser(self):
        state = idle.parse_metrics({
            'live': {'state': 'idle', 'slots': {'active': 0, 'queue_depth': 0}, 'queued': 0},
            'engine': {'running': 0},
        })
        self.assertTrue(state['complete'] and state['idle'])
        self.assertEqual(state['adapter'], 'strata:/metrics')
        busy = idle.parse_metrics({
            'live': {'state': 'generating', 'slots': {'active': 1, 'queue_depth': 0}, 'queued': 0},
            'engine': {'running': 1},
        })
        self.assertFalse(busy['idle'])

    def test_llama_slots_parser(self):
        state = idle.parse_slots([{'id': 0, 'state': 'idle', 'is_processing': False}])
        self.assertTrue(state['complete'] and state['idle'])
        self.assertEqual(state['adapter'], 'llama.cpp:/slots')
        busy = idle.parse_slots([{'id': 0, 'state': 'processing', 'is_processing': True}])
        self.assertFalse(busy['idle'])

    def test_broker_restart_clears_old_jobs(self):
        self.log.write_text("gpu-exec 475b38df-f260-47d7-a8c4-77f40a37604d: running command='old'\nWorker thread started\n")
        rc, _ = idle.wait_for_idle(self.args())
        self.assertEqual(rc, 0)

    def test_command_not_found_closes_job(self):
        self.log.write_text("gpu-exec 475b38df-f260-47d7-a8c4-77f40a37604d: running command='x'\ngpu-exec 475b38df-f260-47d7-a8c4-77f40a37604d: Command not found: x\n")
        rc, _ = idle.wait_for_idle(self.args())
        self.assertEqual(rc, 0)

    def test_active_gpu_batch_in_log_blocks(self):
        self.log.write_text('gpu-exec batch: 1 job(s); llama_running=True\n')
        rc, _ = idle.wait_for_idle(self.args(timeout=0.35, quiet_seconds=0.1))
        self.assertEqual(rc, 3)
        self.log.write_text('gpu-exec batch: 1 job(s)\nllama-server restored and ready after gpu-exec batch\n')
        rc, _ = idle.wait_for_idle(self.args())
        self.assertEqual(rc, 0)


if __name__ == '__main__':
    unittest.main(verbosity=2)
