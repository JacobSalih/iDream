// Runs inside macOS on a Henge virtual Mac, as a LaunchAgent. It keeps the clipboard and GPS location
// in step with the device, and keeps the shared folder mounted.
#import <AppKit/AppKit.h>
#import <CoreLocation/CoreLocation.h>
#include <arpa/inet.h>
#include <dlfcn.h>
#include <netinet/in.h>
#include <objc/message.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>

#define HOST "10.0.2.4"

static int send_all(int fd, const void *p, size_t n) {
    const char *c = p;
    while (n) {
        ssize_t w = send(fd, c, n, 0);
        if (w <= 0) return -1;
        c += w, n -= (size_t)w;
    }
    return 0;
}

static NSData *request(NSString *method, NSString *path, NSData *body, int *status, unsigned long *seq) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return nil;
    struct timeval timeout = {.tv_sec = 40};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof timeout);
    int on = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
    struct sockaddr_in addr = {.sin_family = AF_INET, .sin_port = htons(80)};
    inet_pton(AF_INET, HOST, &addr.sin_addr);
    if (connect(fd, (struct sockaddr *)&addr, sizeof addr) != 0) {
        close(fd);
        return nil;
    }
    NSString *head = [NSString stringWithFormat:@"%@ %@ HTTP/1.1\r\nHost: " HOST "\r\nContent-Length: %lu\r\nConnection: close\r\n\r\n", method, path,
                                                (unsigned long)body.length];
    const char *text = head.UTF8String;
    if (send_all(fd, text, strlen(text)) != 0 || (body.length && send_all(fd, body.bytes, body.length) != 0)) {
        close(fd);
        return nil;
    }
    NSMutableData *all = [NSMutableData data];
    char piece[16384];
    for (;;) {
        ssize_t got = recv(fd, piece, sizeof piece, 0);
        if (got <= 0) break;
        [all appendBytes:piece length:(NSUInteger)got];
    }
    close(fd);
    NSRange end = [all rangeOfData:[NSData dataWithBytes:"\r\n\r\n" length:4] options:0 range:NSMakeRange(0, all.length)];
    if (end.location == NSNotFound) return nil;
    NSString *headers = [[NSString alloc] initWithData:[all subdataWithRange:NSMakeRange(0, end.location)] encoding:NSUTF8StringEncoding];
    if (sscanf(headers.UTF8String, "HTTP/1.1 %d", status) != 1) return nil;
    NSRange found = [headers rangeOfString:@"X-Henge-Seq: "];
    if (found.location != NSNotFound && seq) *seq = strtoul(headers.UTF8String + NSMaxRange(found), NULL, 10);
    NSUInteger start = NSMaxRange(end);
    return [all subdataWithRange:NSMakeRange(start, all.length - start)];
}

static NSInteger lastChange;

static void followDevice(void) {
    unsigned long seq = 0;
    for (BOOL first = YES;; first = NO) {
        int status = 0;
        unsigned long now = seq;
        NSData *body = request(@"GET", [NSString stringWithFormat:@"/.henge/clipboard?since=%lu", first ? ULONG_MAX >> 1 : seq], nil, &status, &now);
        if (!body) {
            sleep(5);
            continue;
        }
        BOOL news = !first && status == 200 && now != seq;
        seq = now;
        if (!news) continue;
        NSString *text = [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding];
        if (!text) continue;
        dispatch_async(dispatch_get_main_queue(), ^{
            NSPasteboard *board = NSPasteboard.generalPasteboard;
            [board clearContents];
            [board setString:text forType:NSPasteboardTypeString];
            lastChange = board.changeCount;
        });
    }
}

static void applySimulatedLocation(double lat, double lon, double alt, double acc, double ts) {
    static id sim = nil;
    static Class clLocClass = Nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dlopen("/System/Library/Frameworks/CoreLocation.framework/CoreLocation", RTLD_LAZY);
        clLocClass = NSClassFromString(@"CLLocation");
        Class simClass = NSClassFromString(@"CLSimulationManager");
        if (simClass) {
            sim = ((id (*)(id, SEL))objc_msgSend)((id)simClass, sel_registerName("alloc"));
            sim = ((id (*)(id, SEL))objc_msgSend)(sim, sel_registerName("init"));
        }
    });
    if (!sim || !clLocClass) return;
    NSDate *date = ts > 0 ? [NSDate dateWithTimeIntervalSince1970:ts] : [NSDate date];
    CLLocationCoordinate2D coord = CLLocationCoordinate2DMake(lat, lon);
    id loc = ((id (*)(id, SEL))objc_msgSend)((id)clLocClass, sel_registerName("alloc"));
    loc = ((id (*)(id, SEL, CLLocationCoordinate2D, CLLocationDistance, CLLocationAccuracy, CLLocationAccuracy, NSDate *))objc_msgSend)(
        loc,
        sel_registerName("initWithCoordinate:altitude:horizontalAccuracy:verticalAccuracy:timestamp:"),
        coord, alt, acc > 0 ? acc : 5.0, 10.0, date);
    if (!loc) return;
    ((void (*)(id, SEL))objc_msgSend)(sim, sel_registerName("stopLocationSimulation"));
    ((void (*)(id, SEL))objc_msgSend)(sim, sel_registerName("clearSimulatedLocations"));
    SEL setRepeat = sel_registerName("setLocationRepeatBehavior:");
    if ([sim respondsToSelector:setRepeat]) {
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(sim, setRepeat, 1);
    }
    SEL setDelivery = sel_registerName("setLocationDeliveryBehavior:");
    if ([sim respondsToSelector:setDelivery]) {
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(sim, setDelivery, 2);
    }
    ((void (*)(id, SEL, id))objc_msgSend)(sim, sel_registerName("appendSimulatedLocation:"), loc);
    ((void (*)(id, SEL))objc_msgSend)(sim, sel_registerName("flush"));
    ((void (*)(id, SEL))objc_msgSend)(sim, sel_registerName("startLocationSimulation"));
}

static void followLocation(void) {
    unsigned long seq = 0;
    for (;;) {
        int status = 0;
        unsigned long now = seq;
        NSData *body = request(@"GET", [NSString stringWithFormat:@"/.henge/location?since=%lu", seq], nil, &status, &now);
        if (!body) {
            sleep(5);
            continue;
        }
        if (status == 200 && now != seq && body.length > 0) {
            seq = now;
            NSDictionary *dict = [NSJSONSerialization JSONObjectWithData:body options:0 error:NULL];
            if ([dict isKindOfClass:[NSDictionary class]]) {
                double lat = [dict[@"latitude"] doubleValue];
                double lon = [dict[@"longitude"] doubleValue];
                double alt = [dict[@"altitude"] doubleValue];
                double acc = [dict[@"horizontalAccuracy"] doubleValue];
                double ts = [dict[@"timestamp"] doubleValue];
                dispatch_async(dispatch_get_main_queue(), ^{
                    applySimulatedLocation(lat, lon, alt, acc, ts);
                });
            }
        }
    }
}

static void checkClipboard(void) {
    NSPasteboard *board = NSPasteboard.generalPasteboard;
    if (board.changeCount == lastChange) return;
    lastChange = board.changeCount;
    if ([board.types containsObject:@"org.nspasteboard.ConcealedType"]) return;
    NSString *text = [board stringForType:NSPasteboardTypeString];
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!data.length) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        int status = 0;
        request(@"PUT", @"/.henge/clipboard", data, &status, NULL);
    });
}

static NSString *mountPoint(void) { return [NSHomeDirectory() stringByAppendingPathComponent:@"iDream"]; }

static void keepMounted(void) {
    NSString *point = mountPoint();
    [NSFileManager.defaultManager createDirectoryAtPath:point withIntermediateDirectories:YES attributes:nil error:NULL];
    struct stat folder, parent;
    if (stat(point.fileSystemRepresentation, &folder) != 0 || stat(NSHomeDirectory().fileSystemRepresentation, &parent) != 0) return;
    if (folder.st_dev != parent.st_dev) return;
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/sbin/mount_webdav"];
    task.arguments = @[ @"-S", @"-v", @"iDream", @"http://" HOST "/", point ];
    task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
    task.standardError = NSFileHandle.fileHandleWithNullDevice;
    [task launchAndReturnError:NULL];
}

int main(void) {
    @autoreleasepool {
        lastChange = NSPasteboard.generalPasteboard.changeCount;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ followDevice(); });
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ followLocation(); });
        keepMounted();
        [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer) { (void)timer; checkClipboard(); }];
        [NSTimer scheduledTimerWithTimeInterval:30 repeats:YES block:^(NSTimer *timer) { (void)timer; keepMounted(); }];
        [NSRunLoop.mainRunLoop run];
    }
    return 0;
}
