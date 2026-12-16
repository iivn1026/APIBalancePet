import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import importlib.util
import tempfile
import unittest
from unittest.mock import patch
from decimal import Decimal

source = Path(__file__).resolve().parents[1] / 'tray_bar.py'
spec = importlib.util.spec_from_file_location('tray_bar', source)
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)


class TrayBarTests(unittest.TestCase):
    def test_clamp_position_inside_work_area(self):
        area = (0, 0, 1920, 1040)
        self.assertEqual(m.clamp_position(500, 500, 120, 36, area), (500, 500))
        self.assertEqual(m.clamp_position(9999, 9999, 120, 36, area), (1800, 1004))
        self.assertEqual(m.clamp_position(-50, -50, 120, 36, area), (0, 0))
        self.assertEqual(m.clamp_position(20, 20, 2200, 36, area), (0, 20))

    def test_bar_state_roundtrip_and_corrupt_file(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'bar.json'
            self.assertIsNone(m.load_bar_state(path))
            m.save_bar_state(1234, 998, path)
            self.assertEqual(m.load_bar_state(path), (1234, 998))
            path.write_text('not json', 'utf-8')
            self.assertIsNone(m.load_bar_state(path))
            path.write_text('{"x": "bad"}', 'utf-8')
            self.assertIsNone(m.load_bar_state(path))

    def test_low_balance_flag(self):
        self.assertTrue(m.low_balance(Decimal('0'), '5'))
        self.assertTrue(m.low_balance(Decimal('5.00'), '5'))
        self.assertFalse(m.low_balance(Decimal('5.01'), '5'))
        self.assertFalse(m.low_balance(None, '5'))

    def test_preview_never_persists_settings_or_position(self):
        app=m.TrayBar.__new__(m.TrayBar)
        app.preview=True
        app.dragged=True
        app.x,app.y=100,200
        with patch.object(m.core,'save_config') as save_config,patch.object(m,'save_bar_state') as save_position:
            app.persist_settings(dict(m.core.DEFAULT))
            app.release(None)
            save_config.assert_not_called()
            save_position.assert_not_called()
        app.preview=False
        with patch.object(m.core,'save_config') as save_config:
            cfg=dict(m.core.DEFAULT)
            app.persist_settings(cfg)
            save_config.assert_called_once_with(cfg)

    def test_pill_image_color_key_and_tone(self):
        normal = m.pill_image(120, 36)
        low = m.pill_image(120, 36, low=True)
        corner = (255, 0, 255)
        self.assertEqual(normal.size, (120, 36))
        self.assertEqual(normal.getpixel((0, 0)), corner)
        self.assertEqual(normal.getpixel((119, 35)), corner)
        self.assertNotEqual(normal.getpixel((60, 18)), corner)
        self.assertNotEqual(normal.getpixel((60, 18)), low.getpixel((60, 18)))
        self.assertEqual(low.getpixel((0, 0)), corner)


if __name__ == '__main__':
    unittest.main()
