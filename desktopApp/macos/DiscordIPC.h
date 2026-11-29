#pragma once

// Discord's local IPC transport. Keep all requests serialized so responses cannot cross.
static std::mutex discordMutex;
static int discordFd = -1;
static NSString *discordClient;

static void discordClose() {
    if (discordFd >= 0) close(discordFd);
    discordFd = -1;
    discordClient = nil;
}

static bool readExact(int fd, void *buffer, size_t length) {
    size_t received = 0;
    while (received < length) {
        ssize_t count = recv(fd, (uint8_t *)buffer + received, length - received, 0);
        if (count <= 0) return false;
        received += count;
    }
    return true;
}

static bool discordFrame(uint32_t opcode, NSData *body) {
    // Both supported Mac architectures are little endian, as required by Discord IPC.
    uint32_t header[] = {opcode, (uint32_t)body.length};
    NSMutableData *frame = [NSMutableData dataWithBytes:header length:sizeof(header)];
    [frame appendData:body];
    return writeAll(discordFd, frame);
}

static NSDictionary *discordResponse(NSString *nonce) {
    for (int attempt = 0; attempt < 16; ++attempt) {
        uint32_t header[2];
        if (!readExact(discordFd, header, sizeof(header)) || header[1] > 1024 * 1024) break;
        NSMutableData *body = [NSMutableData dataWithLength:header[1]];
        if (!readExact(discordFd, body.mutableBytes, body.length)) break;
        if (header[0] == 3) { if (!discordFrame(4, body)) break; continue; }
        if (header[0] != 1) break;
        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
        if (![json isKindOfClass:NSDictionary.class]) break;
        if ([json[@"evt"] isEqual:@"ERROR"]) break;
        if (nonce ? [json[@"nonce"] isEqual:nonce] : [json[@"evt"] isEqual:@"READY"]) return json;
    }
    discordClose();
    return nil;
}

static bool discordConnect(NSString *client) {
    if (discordFd >= 0 && [discordClient isEqualToString:client]) return true;
    discordClose();
    if (!client.length || [client rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location != NSNotFound) return false;
    const char *configuredTmp = getenv("TMPDIR");
    NSString *tmp = configuredTmp ? @(configuredTmp) : NSTemporaryDirectory();
    for (NSString *dir in @[tmp, NSTemporaryDirectory(), @"/tmp"]) {
        for (int i = 0; i < 10 && discordFd < 0; ++i)
            discordFd = connectSocket([dir stringByAppendingPathComponent:[NSString stringWithFormat:@"discord-ipc-%d", i]]);
        if (discordFd >= 0) break;
    }
    if (discordFd < 0) return false;
    uid_t uid; gid_t gid;
    if (getpeereid(discordFd, &uid, &gid) || uid != getuid()) { discordClose(); return false; }
    NSData *hello = [NSJSONSerialization dataWithJSONObject:@{@"v": @1, @"client_id": client} options:0 error:nil];
    if (!discordFrame(0, hello) || !discordResponse(nil)) { discordClose(); return false; }
    discordClient = client;
    return true;
}

static bool discordActivity(id activity) {
    if (discordFd < 0) return false;
    NSString *nonce = NSUUID.UUID.UUIDString;
    NSDictionary *command = @{@"cmd": @"SET_ACTIVITY", @"nonce": nonce,
        @"args": @{@"pid": @(getpid()), @"activity": activity}};
    NSData *body = [NSJSONSerialization dataWithJSONObject:command options:0 error:nil];
    if (!discordFrame(1, body)) { discordClose(); return false; }
    return discordResponse(nonce) != nil;
}
