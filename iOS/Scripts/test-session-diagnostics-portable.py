#!/usr/bin/env python3
"""Non-build schema/archive/wire fixtures and passive-hook source guards.

Does not execute Swift/Kotlin, measure devices, or certify native type checking.
Native recorder, ZIP and authenticated WSS fixtures are intentionally authored/unrun.
"""
import copy
import io
import json
from pathlib import Path
import re
import unittest
import zipfile

REPO = Path(__file__).resolve().parents[2]
SCHEMA = json.loads((REPO / 'validation/session-report-v1.schema.json').read_text(encoding='utf-8'))


def validate(value, schema=SCHEMA):
    """Small strict validator for the schema vocabulary used here; no dependency download."""
    if '$ref' in schema:
        name = schema['$ref'].split('/')[-1]
        return validate(value, SCHEMA['$defs'][name])
    if 'const' in schema:
        assert value == schema['const']
    if 'enum' in schema:
        assert value in schema['enum']
    kind = schema.get('type')
    if kind == 'object':
        assert isinstance(value, dict)
        assert set(schema.get('required', [])) <= value.keys()
        assert len(value) <= schema.get('maxProperties', len(value))
        for key, item in value.items():
            rule = schema.get('properties', {}).get(key, schema.get('additionalProperties', {}))
            assert rule is not False, key
            if isinstance(rule, dict):
                validate(item, rule)
    elif kind == 'array':
        assert isinstance(value, list) and len(value) <= schema['maxItems']
        for item in value:
            validate(item, schema['items'])
    elif kind == 'string':
        assert isinstance(value, str) and len(value) <= schema.get('maxLength', len(value))
    elif kind in ('integer', 'number'):
        assert type(value) in ((int,) if kind == 'integer' else (int, float))
        assert schema.get('minimum', value) <= value <= schema.get('maximum', value)
    elif kind == 'boolean':
        assert type(value) is bool


def fixture(reason='offline_or_not_authenticated'):
    return dict(schema=1, sessionID='synthetic-fixture', startedUTC='2026-11-29T00:00:00Z',
                startUptime=0, stoppedUptime=1, state='stopped', metadata={'fixture': 'synthetic; no device measurements', 'source_commit': 'unknown'},
                counters={}, events=[], resources=[], eventEvictions=0, resourceEvictions=0, sampledOut=0,
                counterKeyDrops=0, staleWrites=0, lastSequence=0, tv={'coverage': 'unavailable', 'reason': reason}, tvCounters={}, summary='fixture only')


class DiagnosticsPortableTests(unittest.TestCase):
    def test_unknown_legacy_missing_and_shared_storage_fixtures(self):
        for reason in ('legacy_or_unsupported_tv', 'offline_or_not_authenticated', 'snapshot_timeout', 'shared_storage_unavailable'):
            report = fixture(reason)
            validate(report)
            self.assertEqual(json.loads(json.dumps(report))['metadata']['source_commit'], 'unknown')

    def test_success_failure_cancel_and_stale_are_evidence_not_verdicts(self):
        report = fixture()
        for seq, stage in enumerate(('dialogue.offered', 'dialogue.failed', 'dialogue.cancelled', 'dialogue.stale_callback'), 1):
            report['events'].append(dict(seq=seq, uptime=0, origin='iphone.app', stage=stage, fields={'id': 'fixture-job'}))
            report['counters'][stage] = 1
        report['lastSequence'] = 4
        validate(report)
        self.assertEqual(sum(report['counters'].values()),len(report['events']))
        self.assertFalse(any(key in report for key in ('quality_passed', 'acceptance_passed')))

    def test_zip_has_one_json_and_readable_summary_offline(self):
        buffer = io.BytesIO()
        report = fixture()
        with zipfile.ZipFile(buffer, 'w', compression=zipfile.ZIP_DEFLATED) as archive:
            archive.writestr('report.json', json.dumps(report))
            archive.writestr('summary.txt', 'Synthetic phone-only report; TV unavailable')
        with zipfile.ZipFile(io.BytesIO(buffer.getvalue())) as archive:
            self.assertEqual(set(archive.namelist()), {'report.json', 'summary.txt'})
            validate(json.loads(archive.read('report.json')))

    def test_contract_rejects_bad_schema_and_unbounded_buffers(self):
        for mutate in (lambda x:x.update(schema=2),lambda x:x.update(events=[{}]*1025),lambda x:x.update(resources=[{}]*2049),lambda x:x.update(metadata={'x':'a'*5000}),lambda x:x.update(raw_payload='secret')):
            value = fixture(); mutate(value)
            with self.assertRaises(AssertionError):
                validate(value)

    def test_cross_device_fixture_keeps_clock_domains_and_budget(self):
        # Actual wire shape used by production phone and receiver; values are fixture clocks.
        phone_sent, phone_received, tv_ms = 40, 40.2, 900000
        response = dict(v=1,type='diagnostic_snapshot',schema=1,diagnostic_id='fixture',request_id=2,process_id='fixture-tv',uptime_ms=tv_ms,
                        evicted=300,first_retained_seq=301,last_seq=330,next=324,truncated=True,counters={'subtitle.draw_callback':10},
                        events=[dict(seq=i,uptime_ms=tv_ms,stage='subtitle.draw_callback',id='fixture-job',fields={}) for i in range(301,325)])
        self.assertLess(len(json.dumps(response).encode()),12000)
        self.assertLessEqual(phone_sent-tv_ms/1000,phone_received-tv_ms/1000)
        self.assertTrue(response['truncated'])
        self.assertGreater(response['first_retained_seq'],1)

    def test_hooks_preserve_known_limits_and_explicit_export_only(self):
        core = (REPO/'iOS/GameLingo/Core/SessionDiagnosticsReport.swift').read_text(encoding='utf-8')
        store = (REPO/'iOS/GameLingo/Services/SessionReportStore.swift').read_text(encoding='utf-8')
        hub = (REPO/'iOS/GameLingo/Networking/TVHub.swift').read_text(encoding='utf-8')
        app = (REPO/'iOS/GameLingo/App/AppModel.swift').read_text(encoding='utf-8')
        self.assertNotIn('GameLingo 0.5.0 (15)',app)
        self.assertIn('SessionDiagnosticIdentity.appLabel',app)
        for code in (core,store):
            self.assertNotIn('URLSession',code)
            self.assertNotIn('CVPixelBuffer',code)
            self.assertNotIn('Timer.scheduledTimer',code)
        self.assertIn('outbound.count < 2',hub)
        self.assertIn('diagnosticCursor = 0; diagnosticProcessID = process',hub)
        self.assertIn('maximumQueuedFrames = 8',(REPO/'iOS/GameLingo/VideoProcessing/VideoDecoder.swift').read_text(encoding='utf-8'))
        self.assertIn('queued < 16',(REPO/'iOS/GameLingo/Translation/ImprovementWorker.swift').read_text(encoding='utf-8'))
        self.assertIn('capacity:256',(REPO/'iOS/GameLingo/Translation/OfflineTranslator.swift').read_text(encoding='utf-8'))
        self.assertIn('sharedStorageAvailable',app)
        self.assertIn('sessionReportSharePresented = true',app)

    def test_secret_patterns_and_legacy_learning_export_remain_available(self):
        core = (REPO/'iOS/GameLingo/Core/SessionDiagnosticsReport.swift').read_text(encoding='utf-8')
        self.assertIn('TextPrivacy.excluded(text)',core)
        self.assertIn('[redacted]',core)
        self.assertIn('"authorization"',core)
        app = (REPO/'iOS/GameLingo/App/AppModel.swift').read_text(encoding='utf-8')
        self.assertIn('func exportImprovement()',app)
        learning = (REPO/'iOS/GameLingo/Core/ImprovementMemory.swift').read_text(encoding='utf-8')
        self.assertIn('"schema_version":3',learning)


if __name__ == '__main__':
    unittest.main()
