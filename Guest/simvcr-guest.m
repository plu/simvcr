// Runs inside a simulator (simctl spawn) and points that simulator to a proxy:
//   simvcr-guest hold <port>  sets the proxy and keeps it set until standard input closes, even if simvcr is killed.
//                             Prints how often something else has replaced it: at the start, and for every line read.
//   simvcr-guest clear        removes a proxy that was left behind.
//
// Each simulator has its own configd, so the Mac is not affected. But that configd copies the Mac's network settings,
// and overwrites the proxy whenever they change. The SCDynamicStore functions exist in the simulator runtime but are
// marked unavailable in the iOS SDK, so they are looked up at run time.
#import <Foundation/Foundation.h>
#import <dlfcn.h>

typedef const void *Store;
typedef void (*Callback)(Store, CFArrayRef, void *);

static Store (*createStore)(CFAllocatorRef, CFStringRef, Callback, void *);
static CFPropertyListRef (*copyValue)(Store, CFStringRef);
static Boolean (*setValue)(Store, CFStringRef, CFPropertyListRef);
static Boolean (*notifyValue)(Store, CFStringRef);
static Boolean (*setNotificationKeys)(Store, CFArrayRef, CFArrayRef);
static Boolean (*setDispatchQueue)(Store, dispatch_queue_t);

static NSString *const key = @"State:/Network/Global/Proxies";
/// Marks our value, so it is never mistaken for a proxy that the Mac uses.
static NSString *const marker = @"SimVCR";

static Store store;
static NSDictionary *ours;
/// What the simulator would use without us.
static NSDictionary *original;
static int losses;

static NSDictionary *readProxies(void) {
  NSDictionary *value = CFBridgingRelease(copyValue(store, (__bridge CFStringRef)key));
  return [value isKindOfClass:NSDictionary.class] ? value : @{};
}

static void writeProxies(NSDictionary *value) {
  if (!setValue(store, (__bridge CFStringRef)key, (__bridge CFDictionaryRef)value)) {
    fprintf(stderr, "cannot write the proxy setting\n");
    exit(1);
  }
  notifyValue(store, (__bridge CFStringRef)key);
}

/// Sets our proxy again if something else replaced it.
static void restoreOurs(void) {
  NSDictionary *current = readProxies();
  if ([current isEqual:ours]) return;
  original = current;
  losses++;
  writeProxies(ours);
}

static void storeChanged(Store changed, CFArrayRef keys, void *info) {
  restoreOurs();
}

static NSDictionary *withoutOurs(NSDictionary *value) {
  return value[marker] || value.count == 0 ? @{@"FTPPassive" : @1} : value;
}

static BOOL loadFunctions(void) {
  void *library = dlopen("/System/Library/Frameworks/SystemConfiguration.framework/SystemConfiguration", RTLD_LAZY);
  if (!library) return NO;
  createStore = dlsym(library, "SCDynamicStoreCreate");
  copyValue = dlsym(library, "SCDynamicStoreCopyValue");
  setValue = dlsym(library, "SCDynamicStoreSetValue");
  notifyValue = dlsym(library, "SCDynamicStoreNotifyValue");
  setNotificationKeys = dlsym(library, "SCDynamicStoreSetNotificationKeys");
  setDispatchQueue = dlsym(library, "SCDynamicStoreSetDispatchQueue");
  return createStore && copyValue && setValue && notifyValue && setNotificationKeys && setDispatchQueue;
}

static void hold(int port) {
  // Ctrl-C reaches this process too. Only the end of the input counts, as it always comes last.
  signal(SIGINT, SIG_IGN);
  signal(SIGTERM, SIG_IGN);
  signal(SIGHUP, SIG_IGN);
  original = withoutOurs(readProxies());
  ours = @{
    marker : @1, @"FTPPassive" : @1,
    @"HTTPEnable" : @1, @"HTTPProxy" : @"127.0.0.1", @"HTTPPort" : @(port),
    @"HTTPSEnable" : @1, @"HTTPSProxy" : @"127.0.0.1", @"HTTPSPort" : @(port),
  };
  // Everything happens on the main queue, so the counter and the setting always agree.
  if (!setNotificationKeys(store, (__bridge CFArrayRef)@[ key ], NULL) ||
      !setDispatchQueue(store, dispatch_get_main_queue())) {
    fprintf(stderr, "cannot watch the proxy setting\n");
    exit(1);
  }
  writeProxies(ours);
  printf("%d\n", losses);
  fflush(stdout);

  dispatch_source_t input = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0, dispatch_get_main_queue());
  dispatch_source_set_event_handler(input, ^{
    char buffer[64];
    ssize_t count = read(STDIN_FILENO, buffer, sizeof buffer);
    if (count <= 0) {
      if ([readProxies() isEqual:ours]) writeProxies(original);
      printf("done\n");
      exit(0);
    }
    restoreOurs();
    for (ssize_t index = 0; index < count; index++) {
      if (buffer[index] == '\n') printf("%d\n", losses);
    }
    fflush(stdout);
  });
  dispatch_resume(input);
  dispatch_main();
}

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    BOOL holds = argc == 3 && strcmp(argv[1], "hold") == 0;
    BOOL clears = argc == 2 && strcmp(argv[1], "clear") == 0;
    int port = holds ? atoi(argv[2]) : 0;
    if ((!holds && !clears) || (holds && (port < 1 || port > 65535))) {
      fprintf(stderr, "usage: simvcr-guest hold <port> | clear\n");
      return 64;
    }
    signal(SIGPIPE, SIG_IGN);
    if (!loadFunctions() || !(store = createStore(NULL, CFSTR("simvcr"), storeChanged, NULL))) {
      fprintf(stderr, "this simulator runtime has no usable SCDynamicStore\n");
      return 1;
    }
    if (holds) hold(port);
    NSDictionary *current = readProxies();
    if (current[marker]) writeProxies(withoutOurs(current));
    return 0;
  }
}
