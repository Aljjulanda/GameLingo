#!/usr/bin/env python3
"""Execute real SQLite SQL contracts and package metadata checks without app builds.

These checks do not execute Swift/Kotlin or certify Apple/Android runtime behavior.
"""
import json
from pathlib import Path
import plistlib
import re
import sqlite3
import unittest

REPO = Path(__file__).resolve().parents[2]
SPATIAL = (REPO / 'iOS/GameLingo/Core/SpatialTranslation.swift').read_text(encoding='utf-8')


def sql(prefix):
    matches = re.findall(r'(?:execute|statement)\("([^"]+)"\)', SPATIAL)
    return next(value for value in matches if value.startswith(prefix))


def migrate(connection, fail=False):
    previous = connection.execute('PRAGMA user_version').fetchone()[0]
    connection.execute('BEGIN IMMEDIATE')
    try:
        if previous == 1:
            connection.execute(sql('ALTER TABLE translations'))
            if fail:
                raise RuntimeError('Synthetic interrupted migration')
            connection.execute(sql('DROP INDEX IF EXISTS translations_age'))
        connection.execute(sql('CREATE TABLE IF NOT EXISTS translations('))
        connection.execute(sql('CREATE INDEX IF NOT EXISTS translations_age'))
        connection.execute(sql('PRAGMA user_version=2'))
        connection.commit()
    except Exception:
        connection.rollback()
        raise


class Upgrade060PortableTests(unittest.TestCase):
    def legacy(self):
        db = sqlite3.connect(':memory:')
        self.addCleanup(db.close)
        db.execute('CREATE TABLE translations(game,version,source,target,origin,observed,PRIMARY KEY(game,version,source))')
        db.execute('INSERT INTO translations VALUES(?,?,?,?,?,?)', ('fixture', 'v1', 'back', 'رجوع', 'command', 1))
        db.execute('CREATE INDEX translations_age ON translations(observed)')
        db.execute('PRAGMA user_version=1')
        db.commit()
        return db

    def test_real_sql_migration_keeps_original_and_is_idempotent(self):
        db = self.legacy()
        migrate(db)
        self.assertEqual(db.execute('PRAGMA user_version').fetchone()[0], 2)
        self.assertEqual(db.execute('SELECT target FROM translations_v1_backup').fetchone()[0], 'رجوع')
        self.assertEqual(db.execute('SELECT count(*) FROM translations').fetchone()[0], 0)
        migrate(db)
        self.assertEqual(db.execute('SELECT count(*) FROM translations_v1_backup').fetchone()[0], 1)

    def test_real_sql_failed_migration_rolls_back_rename(self):
        db = self.legacy()
        with self.assertRaisesRegex(RuntimeError, 'Synthetic'):
            migrate(db, fail=True)
        self.assertEqual(db.execute('PRAGMA user_version').fetchone()[0], 1)
        self.assertEqual(db.execute('SELECT target FROM translations').fetchone()[0], 'رجوع')
        self.assertFalse(db.execute("SELECT 1 FROM sqlite_master WHERE name='translations_v1_backup'").fetchall())

    def test_real_runtime_queries_separate_game_version_and_screen(self):
        db = sqlite3.connect(':memory:')
        self.addCleanup(db.close)
        migrate(db)
        insert = sql('INSERT OR REPLACE INTO translations VALUES')
        lookup = sql('SELECT target,origin FROM translations')
        for screen, target in [('menu', 'رجوع'), ('tutorial', 'الخلف')]:
            db.execute(insert, ('fixture', 'v1', screen, 'back', target, 'command', 1))
        self.assertEqual(db.execute(lookup, ('fixture', 'v1', 'menu', 'back')).fetchone()[0], 'رجوع')
        self.assertEqual(db.execute(lookup, ('fixture', 'v1', 'tutorial', 'back')).fetchone()[0], 'الخلف')
        self.assertIsNone(db.execute(lookup, ('other', 'v1', 'menu', 'back')).fetchone())
        self.assertIsNone(db.execute(lookup, ('fixture', 'v2', 'menu', 'back')).fetchone())

    def test_both_targets_agree_on_extended_handshake(self):
        swift = (REPO / 'iOS/GameLingo/Core/RuntimeMeasurement.swift').read_text(encoding='utf-8')
        kotlin = (REPO / 'android-tv/app/src/main/java/dev/gamelingo/tv/ReceiverCapabilities.kt').read_text(encoding='utf-8')
        swift_features = json.loads('[' + re.search(r'static let supported = \[([^]]+)\]', swift)[1] + ']')
        kotlin_features = json.loads('[' + re.search(r'val features = listOf\(([^)]+)\)', kotlin)[1] + ']')
        self.assertEqual(set(swift_features), set(kotlin_features))
        self.assertTrue({'menu_v1', 'spatial_v1', 'source_lifetime_v1', 'spatial_ack_v1'} <= set(swift_features))
        fixture = {'v': 1, 'type': 'hello', 'features': kotlin_features, 'capability_revision': 1}
        self.assertLess(len(json.dumps(fixture).encode()), 16384)

    def test_app_extension_and_tv_versions_and_app_group_match(self):
        app = plistlib.loads((REPO / 'iOS/GameLingo/Resources/Info.plist').read_bytes())
        widget = plistlib.loads((REPO / 'iOS/GameLingoControls/Info.plist').read_bytes())
        for info in (app, widget):
            self.assertEqual((info['CFBundleShortVersionString'], info['CFBundleVersion']), ('0.6.0', '16'))
        gradle = (REPO / 'android-tv/app/build.gradle').read_text(encoding='utf-8')
        self.assertRegex(gradle, r'versionCode\s+16\b')
        self.assertRegex(gradle, r"versionName\s+'0.6.0'")
        for name in ('iOS/GameLingo/Resources/GameLingo.entitlements', 'iOS/GameLingoControls/GameLingoControls.entitlements'):
            group = plistlib.loads((REPO / name).read_bytes())['com.apple.security.application-groups']
            self.assertEqual(group, ['group.dev.gamelingo.ios'])


if __name__ == '__main__':
    unittest.main()
