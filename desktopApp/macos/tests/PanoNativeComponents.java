package com.arn.scrobble;

import java.io.*;
import java.net.*;
import java.nio.*;
import java.nio.channels.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicReference;
import java.util.regex.Pattern;

// Exercise the real JNI binary without Compose, account credentials, or player permissions.
public class PanoNativeComponents {
    public static native void setEnvironmentVariable(String key, String value);
    public static native void setLogFilePath(String path);
    public static native String getMachineId();
    public static native boolean sendIpcCommand(String command, String arg);
    public static native void startEventLoop();
    public static native void stopEventLoop();
    public static native void refreshSessions();
    public static native void skip(String id);
    public static native void mute(String id);
    public static native void unmute(String id);
    public static native boolean updateDiscordActivity(String client, String name, String state, String details,
        String largeText, long start, long end, String art, String url, boolean playing, int status, String button, String buttonUrl);
    public static native boolean clearDiscordActivity(boolean shutdown);
    private static final CountDownLatch received = new CountDownLatch(1);
    private static String ipcArgument;
    public static void onReceiveIpcCommand(String command, String arg) {
        if (!command.equals("test")) throw new AssertionError(command);
        ipcArgument = arg; received.countDown();
    }
    public static boolean isAppIdAllowed(String app) { return false; }
    public static void onActiveSessionsChanged(String[] ids, String[] names) { check(ids.length == names.length, "session arrays"); }
    public static void onMetadataChanged(String id, String title, String artist, String album, String albumArtist, int track, long duration, float rating, String art, String url) {}
    public static void onPlaybackStateChanged(String id, String state, long position, boolean skip, boolean channel) {}
    public static void onDarkModeChange(boolean dark) {}
    public static void onTrayMenuItemClicked(String item) {}
    public static void onFilePicked(int request, String url) {}
    private static void check(boolean value, String message) { if (!value) throw new AssertionError(message); }

    private static String client(String library, String dataDir, String command, String arg) throws Exception {
        Process child = new ProcessBuilder(Path.of(System.getProperty("java.home"), "bin", "java").toString(),
            "--enable-native-access=ALL-UNNAMED", "-cp", System.getProperty("java.class.path"),
            PanoNativeComponents.class.getName(), library, dataDir, command, arg).redirectError(ProcessBuilder.Redirect.INHERIT).start();
        check(child.waitFor(10, TimeUnit.SECONDS), "IPC client timeout");
        String output = new String(child.getInputStream().readAllBytes(), StandardCharsets.UTF_8).trim();
        check(child.exitValue() == 0, "IPC client exit");
        return output;
    }
    private static byte[] read(SocketChannel channel, int size) throws IOException {
        ByteBuffer data = ByteBuffer.allocate(size);
        while (data.hasRemaining()) if (channel.read(data) < 0) throw new EOFException();
        return data.array();
    }
    private static String frame(SocketChannel channel, int opcode) throws IOException {
        ByteBuffer header = ByteBuffer.wrap(read(channel, 8)).order(ByteOrder.LITTLE_ENDIAN);
        check(header.getInt() == opcode, "Discord opcode");
        return new String(read(channel, header.getInt()), StandardCharsets.UTF_8);
    }
    private static void send(SocketChannel channel, int opcode, String json) throws IOException {
        byte[] text = json.getBytes(StandardCharsets.UTF_8);
        ByteBuffer data = ByteBuffer.allocate(8 + text.length).order(ByteOrder.LITTLE_ENDIAN);
        data.putInt(opcode).putInt(text.length).put(text).flip();
        while (data.hasRemaining()) channel.write(data);
    }
    private static void testDiscord() throws Exception {
        Path socket = Path.of(System.getenv("TMPDIR"), "discord-ipc-0");
        AtomicReference<Throwable> failure = new AtomicReference<>();
        try (ServerSocketChannel server = ServerSocketChannel.open(StandardProtocolFamily.UNIX)) {
            server.bind(UnixDomainSocketAddress.of(socket));
            Thread responder = new Thread(() -> {
                try (SocketChannel channel = server.accept()) {
                    check(frame(channel, 0).contains("123456"), "Discord handshake");
                    send(channel, 1, "{\"evt\":\"READY\"}");
                    for (int i = 0; i < 2; i++) {
                        String command = frame(channel, 1);
                        var matcher = Pattern.compile("\"nonce\"\\s*:\\s*\"([^\"]+)\"").matcher(command);
                        check(matcher.find(), "Discord nonce");
                        if (i == 0) {
                            check(command.contains("音乐 🎵"), "Discord Unicode metadata");
                            send(channel, 3, "ping");
                            check(frame(channel, 4).equals("ping"), "Discord pong");
                        } else check(command.contains("null"), "Discord clear");
                        send(channel, 1, "{\"nonce\":\"" + matcher.group(1) + "\",\"data\":{}}");
                    }
                } catch (Throwable error) { failure.set(error); }
            });
            responder.setDaemon(true); responder.start();
            boolean updated = updateDiscordActivity("123456", "Pano", "音乐 🎵", "Artist", "Album",
                100, 200, "https://example.com/art.jpg", "", true, 0, "Listen", "https://example.com");
            if (!updated) {
                responder.join(1500);
                if (failure.get() != null) throw new AssertionError("Discord mock", failure.get());
                throw new AssertionError("Discord update, socket: " + socket);
            }
            check(clearDiscordActivity(true), "Discord shutdown");
            responder.join(3000);
            check(!responder.isAlive(), "Discord responder timeout");
            if (failure.get() != null) throw new AssertionError("Discord mock", failure.get());
        } finally { Files.deleteIfExists(socket); }
    }
    public static void main(String[] args) throws Exception {
        System.load(args[0]);
        setEnvironmentVariable("PANO_DATA_DIR", args[1]);
        if (args.length == 4) { System.out.println(sendIpcCommand(args[2], args[3])); return; }
        check(!getMachineId().isBlank(), "machine identifier");
        setLogFilePath(Path.of(args[1], "native.log").toString());
        check(!sendIpcCommand("focus-existing", ""), "first instance owns server");
        Thread loop = new Thread(PanoNativeComponents::startEventLoop);
        loop.start();
        try {
            String argument = "测试 🎵 = IPC\nsecond line";
            check(client(args[0], args[1], "test", argument).equals("true"), "second process IPC");
            check(received.await(4, TimeUnit.SECONDS), "IPC delivery");
            check(argument.equals(ipcArgument), "IPC Unicode preserved");
            check(client(args[0], args[1] + "-isolated", "test", "").equals("false"), "data directory isolation");
            refreshSessions();
            skip("unsupported.player"); mute("unsupported.player"); unmute("unsupported.player");
            testDiscord();
            Thread web = new Thread(DesktopWebView::startEventLoop);
            web.start(); DesktopWebView.quit(); web.join(2000);
            check(!web.isAlive(), "WebView event loop shutdown");
        } finally { stopEventLoop(); loop.join(3000); }
        check(!loop.isAlive(), "media event loop shutdown");
        System.out.println("PASS: JNI, Unicode IPC, profile isolation, Discord IPC/ping/clear, WebKit lifecycle, shutdown");
    }
}
