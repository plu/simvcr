// For the integration tests. Runs inside a simulator:
//   simulator-proxy get      prints the port of its proxy, or 0
//   simulator-proxy replace  does what the simulator's configd does when the Mac's network changes
#import <Foundation/Foundation.h>
#import <dlfcn.h>

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    void *library = dlopen("/System/Library/Frameworks/SystemConfiguration.framework/SystemConfiguration", RTLD_LAZY);
    const void *(*create)(CFAllocatorRef, CFStringRef, void *, void *) = dlsym(library, "SCDynamicStoreCreate");
    CFPropertyListRef (*copyValue)(const void *, CFStringRef) = dlsym(library, "SCDynamicStoreCopyValue");
    Boolean (*setValue)(const void *, CFStringRef, CFPropertyListRef) = dlsym(library, "SCDynamicStoreSetValue");
    const void *store = create(NULL, CFSTR("simulator-proxy"), NULL, NULL);
    CFStringRef key = CFSTR("State:/Network/Global/Proxies");
    if (argc == 2 && strcmp(argv[1], "replace") == 0) {
      return setValue(store, key, (__bridge CFDictionaryRef) @{@"FTPPassive" : @1}) ? 0 : 1;
    }
    NSDictionary *value = CFBridgingRelease(copyValue(store, key));
    printf("%d\n", [value[@"HTTPSEnable"] boolValue] ? [value[@"HTTPSPort"] intValue] : 0);
    return 0;
  }
}
