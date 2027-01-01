package io.atermius.mirror;

import android.graphics.Bitmap;
import android.graphics.PixelFormat;
import android.media.Image;
import android.media.ImageReader;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;

import com.genymobile.scrcpy.Options;
import com.genymobile.scrcpy.Workarounds;
import com.genymobile.scrcpy.model.Size;
import com.genymobile.scrcpy.util.Ln;
import com.genymobile.scrcpy.video.ScreenCapture;
import com.genymobile.scrcpy.video.VideoConstraints;
import com.genymobile.scrcpy.wrappers.ServiceManager;

import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.File;
import java.io.FileDescriptor;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.util.Arrays;

/**
 * One authenticated ADB stream owns this helper. No listener, APK installation,
 * clipboard, audio, screen recording, settings changes or command interpreter.
 * The scrcpy capture surface feeds a pull-based MJPEG stream. The client can
 * stop requesting frames without accumulating an encoder or transport backlog.
 */
public final class Mirror {
    private static final byte[] EMPTY = new byte[0];
    private final DataInputStream input = new DataInputStream(new FileInputStream(FileDescriptor.in));
    private final DataOutputStream output = new DataOutputStream(new FileOutputStream(FileDescriptor.out));
    private final Controls controls = new Controls();
    private final ScreenCapture capture = new ScreenCapture(controls::setDisplay, new Options());
    private final Handler main = new Handler(Looper.getMainLooper());
    private final Object lock = new Object();
    private ImageReader reader;
    private Image latest;
    private int generation;
    private int width;
    private int height;
    private Bitmap bitmap;
    private byte[] previous;
    private final ByteArrayOutputStream encoded = new ByteArrayOutputStream();

    public static void main(String[] args) {
        try {
            // adbd may terminate the shell before its EXIT trap runs. Release
            // this session's private JAR as soon as ART has mapped its dex.
            String path = System.getenv("CLASSPATH");
            if (path == null || !path.matches("/data/local/tmp/atermius[.][A-Za-z0-9]{8}/mirror[.]jar")) throw new IOException();
            File jar = new File(path);
            if (!jar.delete() || !jar.getParentFile().delete()) throw new IOException();
            // Keep stdout exclusively for the binary protocol.
            Ln.disableSystemStreams();
            Ln.initLogLevel(Ln.Level.ERROR);
            Looper.prepareMainLooper();
            Workarounds.apply();
            Mirror mirror = new Mirror();
            new Thread(() -> {
                try {
                    mirror.run();
                } catch (Throwable ignored) {
                    // A disconnected ADB stream also ends the session.
                } finally {
                    System.exit(0);
                }
            }, "atermius-mirror").start();
            Looper.loop();
        } catch (Throwable ignored) {
            System.exit(1);
        }
    }

    private void run() throws Exception {
        capture.init(new VideoConstraints(2160, 1, null));
        try {
            startDisplay();
            frame(); // Handshake before clients send input past the payload.
            while (true) {
                int command = input.read();
                if (command == -1 || command == 'Q') return;
                if (command == 'F') {
                    if (capture.getCaptureControl().isResetRequested()) startDisplay();
                    frame();
                    continue;
                }
                int expected = input.readInt();
                int a = input.readInt();
                int b = input.readInt();
                int c = input.readInt();
                if (expected != generation || capture.getCaptureControl().isResetRequested()) {
                    controls.cancel();
                    reply('S', EMPTY);
                    continue;
                }
                if (command == 'C') {
                    Size device = ServiceManager.getDisplayManager().getDisplayInfo(0).getSize();
                    Tree snapshot = Tree.inspect(device.getWidth(), device.getHeight(), width, height);
                    if (capture.getCaptureControl().isResetRequested()) reply('S', EMPTY);
                    else reply(snapshot.status, snapshot.data);
                    continue;
                }
                boolean ok;
                if (command == 'M') ok = controls.mouse(a, b, c);
                else if (command == 'K') ok = controls.key(a, b != 0);
                else return;
                if (!ok) controls.cancel();
                reply(ok ? 'A' : 'E', EMPTY);
            }
        } finally {
            controls.cancel();
            stopDisplay();
            capture.release();
        }
    }

    private void startDisplay() throws Exception {
        controls.cancel();
        stopDisplay();
        capture.getCaptureControl().consumeReset();
        capture.prepare();
        width = capture.getSize().getWidth();
        height = capture.getSize().getHeight();
        generation++;
        previous = null;
        bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888);
        reader = ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, 4);
        reader.setOnImageAvailableListener(source -> {
            synchronized (lock) {
                if (reader != source) return;
                Image image = source.acquireLatestImage();
                if (image == null) return;
                if (latest != null) latest.close();
                latest = image;
                lock.notifyAll();
            }
        }, main);
        capture.start(reader.getSurface());
    }

    private void stopDisplay() {
        capture.stop();
        synchronized (lock) {
            if (latest != null) latest.close();
            latest = null;
            if (reader != null) reader.close();
            reader = null;
        }
        if (bitmap != null) bitmap.recycle();
    }

    private void frame() throws Exception {
        Image image;
        synchronized (lock) {
            long end = SystemClock.elapsedRealtime() + 5000;
            while (latest == null && previous == null) {
                long remaining = end - SystemClock.elapsedRealtime();
                if (remaining <= 0) throw new IOException("Display did not produce a frame");
                lock.wait(remaining);
            }
            image = latest;
            latest = null;
        }
        if (image == null) {
            reply('N', EMPTY);
            return;
        }
        try (Image current = image) {
            Image.Plane plane = current.getPlanes()[0];
            ByteBuffer source = plane.getBuffer();
            int stride = plane.getRowStride();
            if (plane.getPixelStride() != 4 || stride < width * 4) throw new IOException("Unsupported image plane");
            if (stride == width * 4) {
                bitmap.copyPixelsFromBuffer(source);
            } else {
                // Row padding is device-specific and the last row can be short.
                if (pixels == null || pixels.capacity() != width * height * 4)
                    pixels = ByteBuffer.allocateDirect(width * height * 4);
                pixels.clear();
                for (int y = 0; y < height; y++) {
                    source.limit(y * stride + width * 4).position(y * stride);
                    pixels.put(source);
                }
                pixels.flip();
                bitmap.copyPixelsFromBuffer(pixels);
            }
        }
        bitmap.setHasAlpha(false);
        encoded.reset();
        if (!bitmap.compress(Bitmap.CompressFormat.JPEG, 88, encoded) || encoded.size() > 6 * 1024 * 1024)
            throw new IOException("Invalid encoded frame");
        byte[] data = encoded.toByteArray();
        if (Arrays.equals(previous, data)) reply('N', EMPTY);
        else {
            previous = data;
            reply('F', data);
        }
    }

    private ByteBuffer pixels;

    private void reply(int code, byte[] bytes) throws IOException {
        output.writeByte(code);
        output.writeInt(generation);
        output.writeShort(width);
        output.writeShort(height);
        output.writeInt(bytes.length);
        output.write(bytes);
        output.flush();
    }
}
