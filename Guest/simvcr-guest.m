// Runs inside a simulator (simctl spawn) and sets the proxy of that simulator:
//   simvcr-guest set <port>
//   simvcr-guest clear
//
// Each simulator has its own configd, so the Mac is not affected. The SCDynamicStore functions exist in the
// simulator runtime but are marked unavailable in the iOS SDK, so they are looked up at run time.
#import <Foundation/Foundation.h>
#import <dlfcn.h>

typedef const void *Store;
typedef Store (*CreateFunction)(CFAllocatorRef, CFStringRef, void *, void *);
typedef Boolean (*SetFunction)(Store, CFStringRef, CFPropertyListRef);
typedef Boolean (*NotifyFunction)(Store, CFStringRef);

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    BOOL set = argc == 3 && strcmp(argv[1], "set") == 0;
    BOOL clear = argc == 2 && strcmp(argv[1], "clear") == 0;
    int port = set ? atoi(argv[2]) : 0;
    if ((!set && !clear) || (set && (port < 1 || port > 65535))) {
      fprintf(stderr, "usage: simvcr-guest set <port> | clear\n");
      return 64;
    }

    void *library = dlopen("/System/Library/Frameworks/SystemConfiguration.framework/SystemConfiguration", RTLD_LAZY);
    CreateFunction createStore = library ? (CreateFunction)dlsym(library, "SCDynamicStoreCreate") : NULL;
    SetFunction setValue = library ? (SetFunction)dlsym(library, "SCDynamicStoreSetValue") : NULL;
    NotifyFunction notify = library ? (NotifyFunction)dlsym(library, "SCDynamicStoreNotifyValue") : NULL;
    if (!createStore || !setValue) {
      fprintf(stderr, "this simulator runtime has no SCDynamicStore\n");
      return 1;
    }

    NSDictionary *proxies = @{@"FTPPassive" : @1};
    if (set) {
      proxies = @{
        @"FTPPassive" : @1,
        @"HTTPEnable" : @1, @"HTTPProxy" : @"127.0.0.1", @"HTTPPort" : @(port),
        @"HTTPSEnable" : @1, @"HTTPSProxy" : @"127.0.0.1", @"HTTPSPort" : @(port),
      };
    }
    CFStringRef key = CFSTR("State:/Network/Global/Proxies");
    Store store = createStore(NULL, CFSTR("simvcr"), NULL, NULL);
    if (!store || !setValue(store, key, (__bridge CFDictionaryRef)proxies)) {
      fprintf(stderr, "cannot write the proxy setting\n");
      return 1;
    }
    if (notify) notify(store, key);
    return 0;
  }
}
