#!/usr/bin/env python3
"""Portable benchmark-driver checks; never compiles or builds an application."""
import importlib.util
import json
from pathlib import Path
import unittest

IOS = Path(__file__).resolve().parents[1]


def module(name):
    spec = importlib.util.spec_from_file_location(name.replace('-', '_'), IOS/'Benchmarks'/f'{name}.py')
    value = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(value)
    return value


maintenance = module('benchmark-maintenance')
quality = module('benchmark-quality')


class BenchmarkContracts(unittest.TestCase):
    def wire(self, cue, kind='subtitle_show', text='نص اصطناعي', **fields):
        return json.dumps(dict(type=kind, id=cue, translated=text, **fields), ensure_ascii=False, sort_keys=True)

    def test_current_tracker_compile_contains_new_transitive_dependencies(self):
        names = maintenance.source_names('development_0.2.1')
        self.assertTrue({'Dialogue.swift', 'DialogueContent.swift', 'TypewriterSettling.swift', 'TranslationQuality.swift'} <= set(names))
        self.assertEqual(len(names), len(set(names)))

    def test_historical_compile_does_not_import_current_dependencies(self):
        self.assertEqual(maintenance.source_names('baseline_0.2.0'), ['Dialogue.swift', 'DialogueContent.swift'])
        command = maintenance.compile_command('baseline_0.2.0', ['old.swift'], 'benchmark')
        self.assertNotIn('-lsqlite3', command)

    def test_current_compile_has_sqlite_module_and_linker_inputs(self):
        command = maintenance.compile_command('development_0.2.1', ['current.swift'], 'benchmark')
        self.assertEqual(command[command.index('-I')+1], str(IOS/'CSQLite'))
        self.assertIn('-lsqlite3', command)

    def test_only_already_displayed_same_cue_updates_are_suppressed(self):
        first = self.wire(0, frame_ms=42)
        correction = self.wire(0, 'subtitle_update', 'صياغة بديلة', frame_ms=52)
        fresh = self.wire(1, text='لا تفتح الباب', frame_ms=62)
        old = [[first, correction, 'previous:0', fresh, 'gone:1']]
        current = [[first, 'previous:0', fresh, 'gone:1']]
        result = quality.compare_streams(old, current)
        self.assertFalse(result['all_off_equivalent'])
        self.assertTrue(result['stable_publication_equivalent'])
        self.assertEqual(result['suppressed_baseline_updates'], 1)

    def test_first_update_and_fresh_semantic_or_speaker_event_are_preserved(self):
        stream = [self.wire(0, 'subtitle_update'), self.wire(1, text='لا تذهب', speaker={'name':'John'}), self.wire(2, text='خذ 42 قطعة')]
        self.assertEqual(quality.stable_publication_projection([stream]), ([stream], 0))

    def test_translation_geometry_and_clock_regressions_are_not_ignored(self):
        first = self.wire(0, frame_ms=42, x=0.25)
        for changed in [self.wire(0, text='تغيير غير مصرح', frame_ms=42, x=0.25),
                        self.wire(0, frame_ms=43, x=0.25), self.wire(0, frame_ms=42, x=0.5)]:
            with self.subTest(changed=changed), self.assertRaises(AssertionError):
                quality.compare_streams([[first]], [[changed]])

    def test_exact_equivalence_is_reported_only_when_true(self):
        stream = [[self.wire(0), 'gone:0']]
        self.assertTrue(quality.compare_streams(stream, stream)['all_off_equivalent'])

    def test_malformed_fixture_is_not_treated_as_a_control_event(self):
        with self.assertRaises(json.JSONDecodeError):
            quality.stable_publication_projection([['invalid JSON']])


if __name__ == '__main__':
    unittest.main()
