"""Non-build checks. Executes dependency patching and validates integration guards.

Does NOT execute Swift, OAuth, iPhone audio, locked OCR or PS5 rendering.
"""
import importlib.util
import pathlib
import subprocess
import tempfile
import unittest
from unittest.mock import patch

ROOT = pathlib.Path(__file__).resolve().parents[1]


def source(path):
    return (ROOT / path).read_text(encoding='utf-8')


class TwitchPortableTests(unittest.TestCase):
    def test_real_pinned_dependency_patch_enables_local_opus_target(self):
        spec = importlib.util.spec_from_file_location('bootstrap', ROOT / 'Scripts/bootstrap.py')
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        pinned = ROOT / '.build/sources/pylux'
        self.assertTrue((pinned / '.git').exists(), 'Pinned source required; no build is performed')
        actual = subprocess.check_output
        def read_pinned(args, **kwargs):
            return actual(args, **{**kwargs, 'cwd': pinned})
        with tempfile.TemporaryDirectory() as folder:
            target = pathlib.Path(folder)
            (target / 'third-party').mkdir()
            (target / 'lib/src').mkdir(parents=True)
            with patch.object(module.subprocess, 'check_output', side_effect=read_pinned):
                module.patch_pylux(target)
            cmake = (target / 'third-party/CMakeLists.txt').read_text(encoding='utf-8')
            self.assertIn('GIT_TAG ddbe48383984d56acd9e1ab6a090c54ca6b735a6', cmake)
            self.assertIn('if(NOT TARGET Opus::opus)', (target / 'lib/CMakeLists.txt').read_text(encoding='utf-8'))
            self.assertIn('#if CHIAKI_LIB_ENABLE_OPUS', (target / 'lib/src/audioreceiver.c').read_text(encoding='utf-8'))
        self.assertIn('-DCHIAKI_LIB_ENABLE_OPUS=ON', source('Scripts/build-native.sh'))

    def test_output_does_not_change_translator_or_subscribe_to_video(self):
        output = source('GameLingo/Services/TwitchOutput.swift')
        for forbidden in ('CVPixelBuffer', 'Vision', 'AVPlayer', 'OfflineTranslator(', 'client_secret', 'print('):
            self.assertNotIn(forbidden, output)
        self.assertIn('"broadcaster_id":stored.userID,"sender_id":stored.userID', output)
        self.assertIn('kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly', source('GameLingo/Services/KeychainStore.swift'))
        auth = source('GameLingo/Services/TwitchAuthorization.swift')
        for required in ('"S256"', 'KeychainStore.random(32)', '"user:write:chat"', 'host:"127.0.0.1"'):
            self.assertIn(required, auth)

    def test_background_sources_are_explicit_and_real_audio_keeps_pcm_guard(self):
        audio = source('GameLingo/Services/BackgroundAudio.swift')
        policy = source('GameLingo/Core/SessionPolicy.swift')
        self.assertIn('self == .silent || (self == .real && hasPCM)', policy)
        self.assertIn('receivesRemoteAudio: Bool { self == .real }', policy)
        self.assertEqual(audio.count('mode.canPlay(hasPCM:buffer.live)'), 2)  # Recover AND activate.
        renderer = audio.split('nonisolated static func render(', 1)[1].split('private func interruption(', 1)[0]
        self.assertIn('if mode == .real { return buffer.render(frames,into:buffers) }', renderer)
        self.assertLess(renderer.index('return buffer.render('), renderer.index('memset('))
        switch = audio.split('func start(mode selected:', 1)[1].split('func recover(', 1)[0]
        self.assertLess(switch.index('engine?.stop()'), switch.index('mode = selected'))
        self.assertIn('buffer.enable(selected.receivesRemoteAudio)', switch)
        self.assertIn('if !interrupted { lastRecoveryAttempt = -100 }', switch)
        native = source('Native/GLRemotePlay.c')
        self.assertIn('chiaki_session_set_audio_sink', native)
        self.assertIn('if(atomic_load(&s->audio_enabled)) s->decoded_sink.frame_cb', native)
        self.assertIn('GLSessionSetAudio(session', source('GameLingo/RemotePlay/RemotePlayService.swift'))
        app = source('GameLingo/App/AppModel.swift')
        self.assertNotIn('policy.experimentalAudio', app)
        self.assertIn('remote.setAudioEnabled(policy.audioMode.receivesRemoteAudio && policy.wanted)', app)
        self.assertEqual(app.count('remote.setAudioEnabled(policy.audioMode.receivesRemoteAudio)'), 2)
        self.assertIn('remote.onAudio', app)
        self.assertIn('audio.pcm_progress', app)
        self.assertIn('"audio.mode_changed"', app)
        self.assertIn('oldValue.advanced.backgroundAudioMode != settings.advanced.backgroundAudioMode', app)
        self.assertIn('retainedProfileBackgroundAudio: BackgroundAudioMode?', app)
        self.assertIn('value.advanced.backgroundAudioMode = saved', app)
        view = source('GameLingo/Views/TranslationSettingsView.swift')
        self.assertIn('selection:$model.settings.advanced.backgroundAudioMode', view)
        self.assertIn('BackgroundAudioMode.allCases', view)

    def test_existing_automatic_menu_switch_has_both_routes_and_output_guard(self):
        options = source('GameLingo/Core/GameProfiles.swift')
        self.assertIn('usesConfiguredMenus: Bool { automaticMenuTranslationEnabled &&', options)
        pipeline = source('GameLingo/VideoProcessing/FramePipeline.swift')
        self.assertIn('menuOptions.automaticMenuTranslationEnabled && menuIdentity == nil', pipeline)
        self.assertIn('if type == "menu_snapshot", !gameOptions.automaticMenuTranslationEnabled', source('GameLingo/App/AppModel.swift'))


if __name__ == '__main__':
    unittest.main(verbosity=2)
