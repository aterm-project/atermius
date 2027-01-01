package io.atermius.mirror;

import android.os.SystemClock;
import android.view.InputDevice;
import android.view.KeyCharacterMap;
import android.view.KeyEvent;
import android.view.MotionEvent;

import com.genymobile.scrcpy.control.PositionMapper;
import com.genymobile.scrcpy.device.Device;
import com.genymobile.scrcpy.model.Point;
import com.genymobile.scrcpy.model.Position;

import java.util.HashSet;
import java.util.Set;

/** The same X11 keysyms and mouse masks used by Atermius desktop sessions. */
final class Controls {
    private static final int MODE = Device.INJECT_MODE_WAIT_FOR_RESULT;
    private final KeyCharacterMap chars = KeyCharacterMap.load(KeyCharacterMap.VIRTUAL_KEYBOARD);
    private final Set<Integer> held = new HashSet<>();
    private int display;
    private PositionMapper mapper;
    private long downTime;
    private int buttons;
    private int meta;
    private Point last;

    void setDisplay(int id, PositionMapper positions) {
        display = id;
        mapper = positions;
    }

    void cancel() {
        if ((buttons & 1) != 0 && last != null) touch(MotionEvent.ACTION_CANCEL, last);
        for (int key : held) Device.injectKeyEvent(KeyEvent.ACTION_UP, key, 0, 0, display, MODE);
        held.clear();
        buttons = 0;
        meta = 0;
    }

    boolean mouse(int x, int y, int mask) {
        if (mapper == null || mask < 0 || mask > 31 || x < 0 || x >= mapper.getVideoSize().getWidth()
                || y < 0 || y >= mapper.getVideoSize().getHeight()) return false;
        last = mapper.map(new Position(new Point(x, y), mapper.getVideoSize()));
        if (last == null) return false;
        int old = buttons;
        buttons = mask;
        if ((old & 1) != 0 && (mask & 1) == 0 && !touch(MotionEvent.ACTION_UP, last)) return false;
        if ((mask & 1) != 0) return touch((old & 1) == 0 ? MotionEvent.ACTION_DOWN : MotionEvent.ACTION_MOVE, last);
        if ((mask & ~old & 4) != 0) return Device.pressReleaseKeycode(KeyEvent.KEYCODE_BACK, display, MODE);
        if ((mask & ~old & 2) != 0) return Device.pressReleaseKeycode(KeyEvent.KEYCODE_HOME, display, MODE);
        if ((mask & 24) != 0) return scroll(last, (mask & 8) != 0 ? 1 : -1);
        return true;
    }

    private boolean touch(int action, Point p) {
        long now = SystemClock.uptimeMillis();
        if (action == MotionEvent.ACTION_DOWN) downTime = now;
        MotionEvent event = MotionEvent.obtain(downTime, now, action, p.getX(), p.getY(), 0);
        event.setSource(InputDevice.SOURCE_TOUCHSCREEN);
        try {
            return Device.injectEvent(event, display, MODE);
        } finally {
            event.recycle();
        }
    }

    private boolean scroll(Point p, int amount) {
        long now = SystemClock.uptimeMillis();
        MotionEvent.PointerProperties prop = new MotionEvent.PointerProperties();
        prop.id = 0;
        prop.toolType = MotionEvent.TOOL_TYPE_MOUSE;
        MotionEvent.PointerCoords coord = new MotionEvent.PointerCoords();
        coord.x = p.getX();
        coord.y = p.getY();
        coord.setAxisValue(MotionEvent.AXIS_VSCROLL, amount);
        MotionEvent event = MotionEvent.obtain(now, now, MotionEvent.ACTION_SCROLL, 1,
                new MotionEvent.PointerProperties[] {prop}, new MotionEvent.PointerCoords[] {coord},
                0, 0, 1, 1, 0, 0, InputDevice.SOURCE_MOUSE, 0);
        try {
            return Device.injectEvent(event, display, MODE);
        } finally {
            event.recycle();
        }
    }

    boolean key(int symbol, boolean down) {
        int code = codeFor(symbol);
        if (code < 0) {
            if ((symbol >>> 24) == 1) symbol &= 0xffffff;
            if (symbol < 32 || symbol > Character.MAX_CODE_POINT || (symbol >= 0xd800 && symbol <= 0xdfff)) return false;
            if (!down) return true;
            KeyEvent[] events = chars.getEvents(Character.toChars(symbol));
            if (events == null) return false;
            for (KeyEvent event : events) if (!Device.injectEvent(event, display, MODE)) return false;
            return true;
        }
        int bit = 0;
        switch (code) {
            case KeyEvent.KEYCODE_SHIFT_LEFT: bit = KeyEvent.META_SHIFT_ON; break;
            case KeyEvent.KEYCODE_ALT_LEFT: bit = KeyEvent.META_ALT_ON; break;
            case KeyEvent.KEYCODE_CTRL_LEFT: bit = KeyEvent.META_CTRL_ON; break;
            case KeyEvent.KEYCODE_META_LEFT: bit = KeyEvent.META_META_ON; break;
        }
        if (down) {
            held.add(code);
            meta |= bit;
        } else {
            held.remove(code);
            meta &= ~bit;
        }
        return Device.injectKeyEvent(down ? KeyEvent.ACTION_DOWN : KeyEvent.ACTION_UP, code, 0, meta, display, MODE);
    }

    private static int codeFor(int key) {
        if (key >= 'a' && key <= 'z') return KeyEvent.KEYCODE_A + key - 'a';
        if (key >= '0' && key <= '9') return KeyEvent.KEYCODE_0 + key - '0';
        if (key >= 0xffbe && key <= 0xffc9) return KeyEvent.KEYCODE_F1 + key - 0xffbe;
        switch (key) {
            case 0xff08: return KeyEvent.KEYCODE_DEL;
            case 0xff09: return KeyEvent.KEYCODE_TAB;
            case 0xff0d: return KeyEvent.KEYCODE_ENTER;
            case 0xff1b: case 0x1008ff26: return KeyEvent.KEYCODE_BACK;
            case 0xff50: return KeyEvent.KEYCODE_HOME;
            case 0xff51: return KeyEvent.KEYCODE_DPAD_LEFT;
            case 0xff52: return KeyEvent.KEYCODE_DPAD_UP;
            case 0xff53: return KeyEvent.KEYCODE_DPAD_RIGHT;
            case 0xff54: return KeyEvent.KEYCODE_DPAD_DOWN;
            case 0xff55: return KeyEvent.KEYCODE_PAGE_UP;
            case 0xff56: return KeyEvent.KEYCODE_PAGE_DOWN;
            case 0xff57: return KeyEvent.KEYCODE_MOVE_END;
            case 0xff63: return KeyEvent.KEYCODE_INSERT;
            case 0xffff: return KeyEvent.KEYCODE_FORWARD_DEL;
            case 0xffe1: case 0xffe2: return KeyEvent.KEYCODE_SHIFT_LEFT;
            case 0xffe3: case 0xffe4: return KeyEvent.KEYCODE_CTRL_LEFT;
            case 0xffe9: case 0xffea: return KeyEvent.KEYCODE_ALT_LEFT;
            case 0xffeb: case 0xffec: return KeyEvent.KEYCODE_META_LEFT;
            case 0x1008ff65: return KeyEvent.KEYCODE_APP_SWITCH;
            case 0x20: return KeyEvent.KEYCODE_SPACE;
            default: return -1;
        }
    }
}
