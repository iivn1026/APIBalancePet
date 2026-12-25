"""Windows taskbar balance bar. Sits near the system tray and keeps the balance visible."""
import ctypes
from ctypes import wintypes
import json
from pathlib import Path
import queue
import sys
import threading
import time
import tkinter as tk
from tkinter import font as tkfont, ttk, messagebox
from decimal import Decimal
from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageTk
import balance_pet as core
from thought_bubble import ThoughtBubble

ROOT = Path(getattr(sys, '_MEIPASS', Path(__file__).resolve().parent))
BAR_STATE = core.CONFIG.parent / 'bar.json'
TRANSPARENT = '#ff00ff'
INKS = {'idle': '#8c819e', 'normal': '#4a3e68', 'low': '#b34d68'}
DOTS = {'idle': '#bfb5d2', 'normal': '#5fae8c', 'low': '#c9627e'}


def clamp_position(x, y, width, height, area):
    ax, ay, aw, ah = area
    return (max(ax, min(x, ax + max(0, aw - width))), max(ay, min(y, ay + max(0, ah - height))))


def load_bar_state(path=None):
    try:
        saved = json.loads(Path(path or BAR_STATE).read_text('utf-8'))
        return int(saved['x']), int(saved['y'])
    except (OSError, ValueError, KeyError, TypeError):
        return None


def save_bar_state(x, y, path=None):
    path = Path(path or BAR_STATE)
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        temp = path.with_suffix('.tmp')
        temp.write_text(json.dumps({'x': int(x), 'y': int(y)}), 'utf-8')
        temp.replace(path)
    except OSError:
        pass


def low_balance(amount, threshold):
    return amount is not None and amount <= core.number(threshold)


def pill_image(width, height, low=False):
    scale = 3
    mask = Image.new('L', (width * scale, height * scale), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, width * scale - 1, height * scale - 1), radius=height * scale // 2, fill=255)
    mask = mask.resize((width, height), Image.Resampling.LANCZOS).point(lambda p: 255 if p >= 128 else 0)
    edge = ImageChops.subtract(mask, mask.filter(ImageFilter.MinFilter(3)))
    top, bottom = ((253, 243, 246), (247, 228, 233)) if low else ((252, 251, 254), (236, 229, 247))
    gradient = Image.new('RGB', (1, height))
    for y in range(height):
        t = y / max(height - 1, 1)
        gradient.putpixel((0, y), tuple(round(a + (b - a) * t) for a, b in zip(top, bottom)))
    image = Image.new('RGB', (width, height), TRANSPARENT)
    image.paste(gradient.resize((width, height)), (0, 0), mask)
    image.paste('#E2B6C3' if low else '#CFC2E6', (0, 0, width, height), edge)
    return image


class TrayBar:
    HEIGHT = 36

    def __init__(self, preview=False):
        self.preview = preview
        self.cfg = core.DEFAULT.copy() if preview else core.load_config()
        self.root = tk.Tk()
        self.root.tk.call('tk', 'scaling', 96 / 72)
        self.root.option_add('*Font', '{Microsoft YaHei UI} 10')
        self.root.title('APIBalanceTray')
        self.root.overrideredirect(True)
        self.root.configure(bg=TRANSPARENT)
        self.root.wm_attributes('-transparentcolor', TRANSPARENT)
        self.root.wm_attributes('-topmost', bool(self.cfg['topmost']))
        self.root.wm_attributes('-toolwindow', True)
        self.canvas = tk.Canvas(self.root, bg=TRANSPARENT, highlightthickness=0, bd=0)
        self.canvas.pack()
        self.font = tkfont.Font(family='Microsoft YaHei UI', size=13, weight='bold')
        self.balance_state = dict(label='等待设置 API Key', amount='尚未查询', status='右键打开设置', color=INKS['idle'])
        self.tone = 'idle'
        self.usage_report = None
        self.x = self.y = None
        self.width, self.height = 0, self.HEIGHT
        self.area = self.work_area()
        self.draw_pill()
        saved = None if preview else load_bar_state()
        if saved:
            x, y = saved
        else:
            x = self.area[0] + self.area[2] - self.width - 16
            y = self.area[1] + self.area[3] - self.height - 10
        self.x, self.y = clamp_position(x, y, self.width, self.height, self.area)
        self.root.geometry(f'{self.width}x{self.height}+{self.x}+{self.y}')
        self.bubble = ThoughtBubble(self)
        self.canvas.bind('<ButtonPress-1>', self.press)
        self.canvas.bind('<B1-Motion>', self.drag)
        self.canvas.bind('<ButtonRelease-1>', self.release)
        self.canvas.bind('<Enter>', lambda _: self.canvas.configure(cursor='hand2'))
        self.canvas.bind('<Leave>', lambda _: self.canvas.configure(cursor=''))
        self.menu = tk.Menu(self.root, tearoff=False)
        self.menu.add_command(label='立即刷新', command=self.refresh)
        self.menu.add_command(label='设置…', command=self.settings)
        self.menu.add_separator()
        self.menu.add_command(label='退出', command=self.root.destroy)
        self.canvas.bind('<Button-3>', self.right_click)
        self.results = queue.Queue()
        self.busy = False
        self.generation = 0
        self.next_query = time.monotonic() + 1
        self.dialog = None
        self.frame = 0
        self.config_stamp_value = 0 if preview else self.config_stamp()
        self.root.after(80, self.tick)
        if preview:
            self.show_result(('演示余额（模拟数据）', '12.3400 USD', Decimal('12.34'), '',
                              core.summarize_usage({'model_stats': [{'model': '演示模型（非真实数据）', 'total_tokens': 1024, 'actual_cost': '0.001'}]}, core.usage_window(self.cfg))))

    def work_area(self):
        if sys.platform == 'win32':
            try:
                rect = wintypes.RECT()
                if ctypes.windll.user32.SystemParametersInfoW(0x0030, 0, ctypes.byref(rect), 0):
                    return rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top
            except Exception:
                pass
        return 0, 0, self.root.winfo_screenwidth(), self.root.winfo_screenheight()

    def draw_pill(self):
        text = self.balance_state['amount']
        self.font.configure(size=13 if len(text) <= 14 else 11)
        pad_left, pad_right, gap, dot = 12, 14, 7, 6
        width = pad_left + dot + gap + self.font.measure(text) + pad_right
        height = self.HEIGHT
        if self.x is not None and width != self.width:
            self.x = clamp_position(self.x + self.width - width, self.y, width, height, self.area)[0]
        self.width, self.height = width, height
        self.pill_image = ImageTk.PhotoImage(pill_image(width, height, self.tone == 'low'))
        self.canvas.configure(width=width, height=height)
        self.canvas.delete('all')
        self.canvas.create_image(0, 0, image=self.pill_image, anchor='nw')
        mid = height // 2
        self.canvas.create_oval(pad_left, mid - dot // 2, pad_left + dot, mid + dot // 2, fill=DOTS[self.tone], outline='')
        self.canvas.create_text(pad_left + dot + gap, mid, text=text, anchor='w', font=self.font, fill=INKS[self.tone])
        if self.x is not None:
            self.x, self.y = clamp_position(self.x, self.y, width, height, self.area)
            self.root.geometry(f'{width}x{height}+{self.x}+{self.y}')

    def set_state(self, label=None, amount=None, status=None, tone=None):
        for key, value in (('label', label), ('amount', amount), ('status', status)):
            if value is not None:
                self.balance_state[key] = value
        if tone is not None:
            self.tone = tone
        self.balance_state['color'] = INKS[self.tone]
        self.draw_pill()

    def show_usage(self, report=None):
        self.usage_report = report
        self.bubble.render()

    def show_result(self, result):
        label, value, n, detail, usage = result
        low = low_balance(n, self.cfg['threshold'])
        status = detail or ('更新于 ' + time.strftime('%H:%M:%S'))
        self.set_state(label=label + (' · 余额偏低' if low else ''), amount=value, status=status, tone='low' if low else 'normal')
        self.show_usage(usage)

    def show_error(self, error):
        self.set_state(label='本次查询失败', amount='暂不可用', status=error, tone='low')
        self.show_usage(None)

    def press(self, e):
        self.anchor = (e.x_root - self.x, e.y_root - self.y)
        self.press_at = (e.x_root, e.y_root)
        self.dragged = False
        self.cloud_was_visible = self.bubble.visible

    def drag(self, e):
        if not self.dragged and abs(e.x_root - self.press_at[0]) + abs(e.y_root - self.press_at[1]) > 5:
            self.dragged = True
        if not self.dragged:
            return
        self.bubble.hide()
        self.x, self.y = clamp_position(e.x_root - self.anchor[0], e.y_root - self.anchor[1], self.width, self.height, self.area)
        self.root.geometry(f'+{self.x}+{self.y}')

    def release(self, e):
        if self.dragged:
            if not self.preview:
                save_bar_state(self.x, self.y)
            return
        self.menu.unpost()
        if self.cloud_was_visible:
            self.bubble.hide()
            return
        if self.cfg['key']:
            self.refresh()
        self.bubble.show()

    def right_click(self, e):
        self.bubble.hide()
        try:
            self.menu.tk_popup(e.x_root, e.y_root)
        finally:
            self.menu.grab_release()

    def config_stamp(self):
        try:
            return core.CONFIG.stat().st_mtime_ns
        except OSError:
            return 0

    def watch_config(self):
        if self.preview:
            return
        stamp = self.config_stamp()
        if stamp == self.config_stamp_value:
            return
        self.config_stamp_value = stamp
        self.cfg = core.load_config()
        self.root.attributes('-topmost', bool(self.cfg['topmost']))
        self.generation += 1
        self.next_query = 0
        if self.cfg['key']:
            self.set_state(status='正在查询…')
            self.bubble.render()
        else:
            self.set_state(label='等待设置 API Key', amount='尚未查询', status='右键打开设置', tone='idle')
            self.show_usage(None)

    def tick(self):
        self.bubble.poll()
        self.frame += 1
        try:
            generation, result, error = self.results.get_nowait()
            self.busy = False
            if generation == self.generation:
                if error:
                    self.show_error(error)
                else:
                    self.show_result(result)
        except queue.Empty:
            pass
        if self.frame % 12 == 0:
            self.watch_config()
        if not self.preview and self.cfg['key'] and time.monotonic() >= self.next_query and not self.busy:
            self.refresh()
        self.root.after(80, self.tick)

    def refresh(self):
        if self.preview or self.busy:
            return
        if not self.cfg['key']:
            self.set_state(label='等待设置 API Key', amount='尚未查询', status='右键打开设置', tone='idle')
            self.show_usage(None)
            return
        self.busy = True
        self.next_query = time.monotonic() + int(self.cfg['interval'])
        self.set_state(status='正在查询…')
        self.bubble.render()
        cfg, generation = self.cfg.copy(), self.generation
        def worker():
            try:
                self.results.put((generation, core.fetch(cfg), None))
            except ValueError as e:
                self.results.put((generation, None, str(e)))
            except Exception:
                self.results.put((generation, None, '查询失败，请检查设置后重试。'))
        threading.Thread(target=worker, daemon=True).start()

    def persist_settings(self, cfg):
        if not self.preview:
            core.save_config(cfg)

    def settings(self):
        self.bubble.hide()
        if self.dialog and self.dialog.winfo_exists():
            self.dialog.lift()
            return
        d = self.dialog = tk.Toplevel(self.root)
        d.title('APIBalanceTray · 设置')
        d.attributes('-topmost', True)
        d.resizable(False, False)
        outer = ttk.Frame(d, padding=16)
        outer.pack(fill='both', expand=True)
        ttk.Label(outer, text='任务栏余额条设置', font=('Microsoft YaHei UI', 13, 'bold')).pack(anchor='w', pady=(0, 10))
        variables = {}
        fields = [('url', '请求地址（HTTPS 站点地址）'), ('api_path', '余额接口路径'), ('key', 'API Key（在本机加密保存）'),
                  ('interval', '自动刷新间隔 / 秒（60～86400）'), ('threshold', '低余额提示阈值（接口货币单位）')]
        for name, title in fields:
            ttk.Label(outer, text=title).pack(anchor='w', pady=(5, 2))
            value = variables[name] = tk.StringVar(value=str(self.cfg.get(name, core.DEFAULT[name])))
            ttk.Entry(outer, textvariable=value, show='●' if name == 'key' else '', width=46).pack(fill='x')
        ttk.Label(outer, text='与桌宠共用 settings.json，任一方保存后两边都会生效。', foreground='#686E7B').pack(anchor='w', pady=(4, 12))
        footer = ttk.Frame(outer)
        footer.pack(fill='x')
        def save():
            try:
                cfg = self.cfg.copy()
                cfg.update({k: v.get().strip() for k, v in variables.items()})
                cfg['api_path'] = cfg['api_path'] or '/v1/usage'
                if cfg['url']:
                    core.endpoint(cfg['url'], cfg['api_path'])
                elif cfg['key']:
                    raise ValueError('填写 API Key 后，也需要填写请求地址。')
                if any(c.isspace() for c in cfg['key']):
                    raise ValueError('API Key 不能含空格或换行。')
                cfg['interval'] = int(cfg['interval'])
                if not 60 <= cfg['interval'] <= 86400:
                    raise ValueError('刷新间隔需为 60～86400 秒。')
                if core.number(cfg['threshold']) < 0:
                    raise ValueError('阈值不能小于 0。')
                self.persist_settings(cfg)
            except (ValueError, OSError) as e:
                messagebox.showerror('无法保存', str(e), parent=d)
                return
            self.cfg = cfg
            self.config_stamp_value = self.config_stamp()
            self.root.attributes('-topmost', cfg['topmost'])
            self.generation += 1
            self.next_query = 0
            self.set_state(label='等待新查询', amount='—', status='右键可重新设置', tone='idle')
            self.show_usage(None)
            d.destroy()
            self.refresh()
        ttk.Button(footer, text='保存', command=save).pack(side='right')
        ttk.Button(footer, text='取消', command=d.destroy).pack(side='right', padx=8)
        d.protocol('WM_DELETE_WINDOW', d.destroy)
        d.update_idletasks()
        x = max(0, (self.root.winfo_screenwidth() - d.winfo_reqwidth()) // 2)
        y = max(0, (self.root.winfo_screenheight() - d.winfo_reqheight()) // 3)
        d.geometry(f'+{x}+{y}')


if __name__ == '__main__':
    try:
        ctypes.windll.shcore.SetProcessDpiAwareness(1)
    except Exception:
        pass
    app = TrayBar(preview='--preview' in sys.argv)
    if '--smoke-test' in sys.argv:
        app.root.after(1600, app.root.destroy)
    app.root.mainloop()
