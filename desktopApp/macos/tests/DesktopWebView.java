package com.arn.scrobble;
public class DesktopWebView {
    public static native void startEventLoop();
    public static native void quit();
    public static void onCallback(String url, String[] cookies) {}
}
