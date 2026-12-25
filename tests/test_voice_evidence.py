import importlib.util
import sys
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'bridge'))
import voice_evidence as evidence


def voice(local=2, sender='self', **extra):
    return dict(local_id=local, shard='a', sender_username=sender, type='语音', create_time=time.time(), **extra)


class VoiceEvidenceTest(unittest.TestCase):
    def test_only_new_outgoing_voice_is_evidence(self):
        baseline = {('a', '1')}
        invalid = [voice(1), voice(sender='other'), dict(voice(), type='文本'),
                   dict(voice(), create_time=0), dict(voice(), local_id=None)]
        for row in invalid:
            self.assertFalse(evidence.confirm(SimpleNamespace(get_messages=lambda *a, **k: [row]),
                             'target', 'self', baseline, time.time(), delays=(0,)))
        self.assertTrue(evidence.confirm(SimpleNamespace(get_messages=lambda *a, **k: [voice()]),
                        'target', 'self', baseline, time.time(), delays=(0,)))

    def test_delayed_record_is_rechecked_without_resending(self):
        db = SimpleNamespace(get_messages=Mock(side_effect=[[], RuntimeError(), [voice()]]))
        sleep = Mock()
        self.assertTrue(evidence.confirm(db, 'target', 'self', set(), time.time(), delays=(0,.1,.2), sleep=sleep))
        self.assertEqual(db.get_messages.call_count, 3)
        self.assertEqual(sleep.call_count, 2)

    def test_database_failure_never_proves_failure(self):
        db = SimpleNamespace(get_messages=Mock(side_effect=RuntimeError()))
        self.assertIsNone(evidence.snapshot(db, 'target'))
        self.assertFalse(evidence.confirm(db, 'target', 'self', None, time.time(), delays=(0,)))
        self.assertFalse(evidence.confirm(db, 'target', '', set(), time.time(), delays=(0,)))

    def test_real_voice_mixin_confirms_and_keeps_uncertain_handled(self):
        fake = SimpleNamespace(ROOT=str(ROOT), time=time, log=Mock(), voice_reply=SimpleNamespace(deliver=Mock(return_value=True)))
        with patch.dict(sys.modules, {'engine':fake,'cover_audio':SimpleNamespace()}):
            spec=importlib.util.spec_from_file_location('adapt_voice_mixin', ROOT/'bridge'/'voice_mixin.py')
            module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
        bot=module.VoiceMixin()
        bot.group_is_alive=lambda u:True;bot.account_send_allowed=lambda *a:True
        bot.send_policy_allows=lambda *a:True;bot.ACCOUNT={'hwnd':1};bot.me='self';bot.db=Mock();bot.send_lock=Mock()
        for confirmed in (True,False):
            with patch.object(evidence,'snapshot',return_value=set()), patch.object(evidence,'confirm',return_value=confirmed):
                out={};self.assertTrue(bot.send_voice_reply('text','who','target',outcome=out))
                self.assertEqual(out['Status'],'confirmed' if confirmed else 'unconfirmed')
        fake.voice_reply.deliver.return_value=False
        self.assertFalse(bot.send_voice_reply('text','who','target'))

if __name__ == '__main__':
    unittest.main()
