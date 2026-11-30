// Steam Accessible focus guard: stops Steam from bringing itself to the front.
//
// steam-a11y.sh loads this into Steam through DYLD_INSERT_LIBRARIES. Inside Steam's processes it
// refuses Steam's own requests to make Steam the active app, unless Steam is already in front or
// the user has just clicked or typed into it (a menu bar item, say). Switching to Steam yourself
// (Command-Tab, the Dock, Mission Control, Steam Accessible) is done by macOS, not by Steam, so it
// still works.
//
// Steam draws its interface in a separate "Steam Helper" process, so the guard follows Steam into
// the processes it starts from its own bundle, and keeps itself out of everything else (games).

#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <libproc.h>
#include <mach-o/dyld.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

extern char **environ;

static const char kEnvName[] = "DYLD_INSERT_LIBRARIES";
// a request this soon after the user clicked or typed into Steam counts as theirs
static const CFTimeInterval kUserGrace = 1.5;

static CFAbsoluteTime gLastUserAction;
static char gGuardPath[PATH_MAX];  // this library, re-added for Steam's own child processes
static char gProcName[64] = "Steam";
// NotProton (a Steam add-on) passes the whole DYLD_INSERT_LIBRARIES list on to Steam's processes
// and keeps it from games itself; when it is loaded, leave the environment to it
static BOOL gNotProton;

#pragma mark - logging

static void guardLog(const char *fmt, ...) {
  const char *home = getenv("HOME");
  if (!home) return;
  char path[PATH_MAX];
  snprintf(path, sizeof path, "%s/Library/Logs/steam-a11y.log", home);
  FILE *f = fopen(path, "a");
  if (!f) return;
  time_t now = time(NULL);
  char stamp[32];
  strftime(stamp, sizeof stamp, "%F %T", localtime(&now));
  fprintf(f, "%s focus guard (%s %d): ", stamp, gProcName, getpid());
  va_list ap;
  va_start(ap, fmt);
  vfprintf(f, fmt, ap);
  va_end(ap);
  fputc('\n', f);
  fclose(f);
}

// the libraries the request came through, innermost first, e.g. "AppKit < steamui.dylib"
static void logBlocked(const char *what) {
  NSMutableArray<NSString *> *images = [NSMutableArray array];
  NSArray<NSString *> *frames = [NSThread callStackSymbols];
  for (NSUInteger i = 2; i < frames.count && images.count < 5; i++) {
    NSArray<NSString *> *parts = [frames[i] componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    parts = [parts filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
    if (parts.count < 2) continue;
    NSString *image = parts[1];
    if (![images.lastObject isEqualToString:image]) [images addObject:image];
  }
  guardLog("blocked %s via %s", what, [images componentsJoinedByString:@" < "].UTF8String);
}

#pragma mark - which processes are Steam

static BOOL hasSuffix(const char *s, const char *suffix) {
  size_t a = strlen(s), b = strlen(suffix);
  return a >= b && strcmp(s + a - b, suffix) == 0;
}

static BOOL isSteamPath(const char *path) {
  if (!path) return NO;
  if (strstr(path, "/Steam.AppBundle/")) return YES;
  const char *slash = strrchr(path, '/');
  const char *name = slash ? slash + 1 : path;
  return strcmp(name, "steam_osx") == 0;
}

static BOOL isSteamPid(pid_t pid) {
  char path[PROC_PIDPATHINFO_MAXSIZE];
  return pid > 0 && proc_pidpath(pid, path, sizeof path) > 0 && isSteamPath(path);
}

// Steam may come forward when it is already in front (one Steam process handing focus to another)
// or right after the user clicked or typed into it.
static BOOL mayActivate(void) {
  if (isSteamPid(NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier)) return YES;
  return CFAbsoluteTimeGetCurrent() - gLastUserAction < kUserGrace;
}

#pragma mark - activation hooks

static void (*origActivateIgnoring)(id, SEL, BOOL);
static void hookActivateIgnoring(id self, SEL _cmd, BOOL ignore) {
  if (mayActivate()) { origActivateIgnoring(self, _cmd, ignore); return; }
  logBlocked("activateIgnoringOtherApps");
}

static void (*origActivate)(id, SEL);
static void hookActivate(id self, SEL _cmd) {
  if (mayActivate()) { origActivate(self, _cmd); return; }
  logBlocked("activate");
}

static BOOL (*origRunningActivate)(id, SEL, NSApplicationActivationOptions);
static BOOL hookRunningActivate(id self, SEL _cmd, NSApplicationActivationOptions opts) {
  pid_t target = [(NSRunningApplication *)self processIdentifier];
  if (!isSteamPid(target) || mayActivate()) return origRunningActivate(self, _cmd, opts);
  logBlocked("activateWithOptions");
  return NO;
}

static void (*origSendEvent)(id, SEL, NSEvent *);
static void hookSendEvent(id self, SEL _cmd, NSEvent *event) {
  switch (event.type) {
    case NSEventTypeLeftMouseDown:
    case NSEventTypeRightMouseDown:
    case NSEventTypeOtherMouseDown:
    case NSEventTypeKeyDown:
      gLastUserAction = CFAbsoluteTimeGetCurrent();
      break;
    default:
      break;
  }
  origSendEvent(self, _cmd, event);
}

static void swap(Class cls, SEL sel, IMP replacement, IMP *original) {
  Method m = class_getInstanceMethod(cls, sel);
  if (m) *original = method_setImplementation(m, replacement);
}

#pragma mark - following Steam into its child processes

// A DYLD_INSERT_LIBRARIES list with this library taken out, and put back at the end if `add`.
// Other entries (NotProton's, say) are kept as they are.
static void editList(const char *list, BOOL add, char *out, size_t cap) {
  out[0] = '\0';
  if (list) {
    char *copy = strdup(list), *save = NULL;
    for (char *t = copy ? strtok_r(copy, ":", &save) : NULL; t; t = strtok_r(NULL, ":", &save)) {
      if (strcmp(t, gGuardPath) == 0) continue;
      if (out[0]) strlcat(out, ":", cap);
      strlcat(out, t, cap);
    }
    free(copy);
  }
  if (add) {
    if (out[0]) strlcat(out, ":", cap);
    strlcat(out, gGuardPath, cap);
  }
}

// envp for a new process: this library added if the program is Steam's own, removed otherwise.
// Returns NULL when envp can be used as is; the caller frees the result (one block).
static char **childEnv(const char *path, char *const envp[]) {
  if (!envp || !gGuardPath[0] || gNotProton) return NULL;
  size_t n = 0, existing = SIZE_MAX, nameLen = sizeof kEnvName - 1;
  for (; envp[n]; n++)
    if (strncmp(envp[n], kEnvName, nameLen) == 0 && envp[n][nameLen] == '=') existing = n;
  const char *old = existing == SIZE_MAX ? NULL : envp[existing] + nameLen + 1;
  char value[8192];
  editList(old, isSteamPath(path), value, sizeof value);
  if (old ? strcmp(old, value) == 0 : !value[0]) return NULL;

  size_t entryLen = value[0] ? nameLen + 1 + strlen(value) + 1 : 0;
  char **out = malloc((n + 2) * sizeof *out + entryLen);
  if (!out) return NULL;
  size_t j = 0;
  for (size_t i = 0; i < n; i++)
    if (i != existing) out[j++] = envp[i];
  if (entryLen) {
    char *entry = (char *)(out + n + 2);
    snprintf(entry, entryLen, "%s=%s", kEnvName, value);
    out[j++] = entry;
  }
  out[j] = NULL;
  return out;
}

static int guardPosixSpawn(pid_t *pid, const char *path, const posix_spawn_file_actions_t *fa,
                           const posix_spawnattr_t *attr, char *const argv[], char *const envp[]) {
  char **env = childEnv(path, envp);
  int r = posix_spawn(pid, path, fa, attr, argv, env ? env : envp);
  free(env);
  return r;
}

static int guardPosixSpawnp(pid_t *pid, const char *file, const posix_spawn_file_actions_t *fa,
                            const posix_spawnattr_t *attr, char *const argv[], char *const envp[]) {
  char **env = childEnv(file, envp);
  int r = posix_spawnp(pid, file, fa, attr, argv, env ? env : envp);
  free(env);
  return r;
}

static int guardExecve(const char *path, char *const argv[], char *const envp[]) {
  char **env = childEnv(path, envp);
  int r = execve(path, argv, env ? env : envp);
  free(env);
  return r;
}

#define INTERPOSE(replacement, original)                                          \
  __attribute__((used)) static const struct { const void *r, *o; } interpose_##original \
      __attribute__((section("__DATA,__interpose"))) = {(const void *)&replacement, (const void *)&original}

INTERPOSE(guardPosixSpawn, posix_spawn);
INTERPOSE(guardPosixSpawnp, posix_spawnp);
INTERPOSE(guardExecve, execve);

#pragma mark - setup

__attribute__((constructor)) static void focusGuardInit(void) {
  Dl_info self;
  if (dladdr((void *)focusGuardInit, &self) && self.dli_fname)
    strlcpy(gGuardPath, self.dli_fname, sizeof gGuardPath);

  for (uint32_t i = 0, n = _dyld_image_count(); i < n; i++) {
    const char *image = _dyld_get_image_name(i);
    if (image && hasSuffix(image, "/notproton.dylib")) gNotProton = YES;
  }

  // children get this library back only through childEnv, and only if they are Steam's;
  // anything else in the list stays
  const char *inherited = getenv(kEnvName);
  if (inherited && gGuardPath[0] && !gNotProton) {
    char rest[8192];
    editList(inherited, NO, rest, sizeof rest);
    if (rest[0]) setenv(kEnvName, rest, 1);
    else unsetenv(kEnvName);
  }

  char exe[PATH_MAX];
  uint32_t size = sizeof exe;
  if (_NSGetExecutablePath(exe, &size) != 0 || !isSteamPath(exe)) {
    gGuardPath[0] = '\0';  // not Steam: do nothing, and pass nothing on
    return;
  }
  const char *slash = strrchr(exe, '/');
  strlcpy(gProcName, slash ? slash + 1 : exe, sizeof gProcName);

  Class app = [NSApplication class];
  swap(app, @selector(activateIgnoringOtherApps:), (IMP)hookActivateIgnoring, (IMP *)&origActivateIgnoring);
  swap(app, @selector(activate), (IMP)hookActivate, (IMP *)&origActivate);
  swap(app, @selector(sendEvent:), (IMP)hookSendEvent, (IMP *)&origSendEvent);
  swap([NSRunningApplication class], @selector(activateWithOptions:), (IMP)hookRunningActivate,
       (IMP *)&origRunningActivate);

  [[NSNotificationCenter defaultCenter] addObserverForName:NSMenuDidSendActionNotification
                                                    object:nil
                                                     queue:nil
                                                usingBlock:^(NSNotification *note) {
    gLastUserAction = CFAbsoluteTimeGetCurrent();
  }];

  // Chromium's renderer, GPU and utility processes carry --type=; only log the ones with windows
  BOOL worker = NO;
  for (NSString *arg in NSProcessInfo.processInfo.arguments) worker |= [arg hasPrefix:@"--type="];
  if (!worker) guardLog(gNotProton ? "on, NotProton passes it on" : "on");
}
