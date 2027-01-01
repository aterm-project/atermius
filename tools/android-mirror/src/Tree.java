package io.atermius.mirror;

import android.app.UiAutomation;
import android.graphics.Rect;
import android.os.Build;
import android.os.Looper;
import android.os.SystemClock;
import android.view.accessibility.AccessibilityNodeInfo;

import org.json.JSONArray;
import org.json.JSONObject;

import java.nio.charset.StandardCharsets;

/** A short-lived read of the active window. No XML on disk or editable values. */
final class Tree {
    private final JSONArray items = new JSONArray();
    private final long deadline = SystemClock.elapsedRealtime() + 2500;
    private int nodes;
    int status = 'U'; // unavailable
    byte[] data = new byte[0];

    static Tree inspect(int nativeW, int nativeH, int w, int h) {
        Tree tree = new Tree();
        UiAutomation ui = null;
        try {
            // The shell-side constructor is used by UI Automator. It is not
            // part of the app SDK and some vendors do not expose it.
            Object link = Class.forName("android.app.UiAutomationConnection").getConstructor().newInstance();
            ui = UiAutomation.class.getConstructor(Looper.class, Class.forName("android.app.IUiAutomationConnection"))
                    .newInstance(Looper.getMainLooper(), link);
            UiAutomation.class.getMethod("connect", int.class).invoke(ui, UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES);
            AccessibilityNodeInfo root = ui.getRootInActiveWindow();
            if (root == null) return tree;
            if (!tree.visit(root, nativeW, nativeH, w, h, 0, -1)) {
                tree.status = 'P';
                return tree;
            }
            byte[] json = tree.items.toString().getBytes(StandardCharsets.UTF_8);
            if (json.length <= 48 * 1024) {
                tree.data = json;
                tree.status = 'C';
            }
        } catch (Exception | LinkageError ignored) {
            // A restricted device can still be driven using frames and OCR.
        } finally {
            if (ui != null) {
                try {
                    UiAutomation.class.getMethod("disconnect").invoke(ui);
                } catch (Exception ignored) {}
            }
        }
        return tree;
    }

    private boolean visit(AccessibilityNodeInfo node, int nw, int nh, int w, int h, int depth, int parent) throws Exception {
        try {
            if (node.isPassword() || (Build.VERSION.SDK_INT >= 34 && node.isAccessibilityDataSensitive())) return false;
            if (++nodes > 1200 || depth > 64 || SystemClock.elapsedRealtime() > deadline)
                throw new IllegalStateException("Incomplete tree");
            Rect bounds = new Rect();
            node.getBoundsInScreen(bounds);
            String role = String.valueOf(node.getClassName());
            role = role.substring(role.lastIndexOf('.') + 1);
            boolean edit = node.isEditable() || role.endsWith("EditText");
            if (node.isVisibleToUser() && bounds.intersect(0, 0, nw, nh) && items.length() < 120) {
                CharSequence text = edit ? null : node.getText();
                if (!edit && (text == null || text.length() == 0)) text = node.getContentDescription();
                if (text != null || node.isClickable() || edit) {
                    int id = items.length();
                    String label = text == null ? "" : text.subSequence(0, Math.min(120, text.length())).toString();
                    items.put(new JSONObject().put("id", id).put("parent", parent)
                            .put("role", role.substring(0, Math.min(48, role.length())))
                            .put("name", label).put("clickable", node.isClickable() && node.isEnabled())
                            .put("x", (int) ((long) bounds.centerX() * w / nw))
                            .put("y", (int) ((long) bounds.centerY() * h / nh)));
                    parent = id;
                }
            }
            if (edit) return true;
            int count = node.getChildCount();
            if (count > 1200) throw new IllegalStateException("Too many children");
            for (int i = 0; i < count; i++) {
                AccessibilityNodeInfo child = node.getChild(i);
                if (child != null && !visit(child, nw, nh, w, h, depth + 1, parent)) return false;
            }
            return true;
        } finally {
            node.recycle();
        }
    }
}
