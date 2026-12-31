#ifdef MEDECOMP_IOS

// Платформенный слой iOS/iPadOS — аналог android.cpp. Настоящий UIKit нужен только
// оболочке приложения: выбор файлов, безопасная область экрана, лист «Поделиться».
// Игра обращается к эмулированному слою Apple (port/src/apple, uikit.cpp) — он не меняется.

#include <SDL_hints.h>

#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include <atomic>
#include <set>
#include <string>
#include <vector>

#import <AVFoundation/AVFoundation.h>
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include "port/brand.h"
#include "port/files.h"
#include "port/platform.h"
#include "settings.h"

namespace port {
namespace platform {
namespace {

std::atomic<int> s_pickState;  // 0 — покой, 1 — выбор/копирование, 2 — результат готов
std::string s_pickResult;      // путь или закладка; «-» — отмена
std::string s_pickDir;         // куда копировать выбранный файл
bool s_pickFolder;             // выбирать папку (закладкой) вместо файла
std::atomic<bool> s_restart;

std::string readFile(const std::string& path) {
    std::string out;
    if (FILE* f = fopen(path.c_str(), "rb")) {
        char buf[4096];
        for (size_t n; (n = fread(buf, 1, sizeof buf, f)) > 0;) out.append(buf, n);
        fclose(f);
    }
    return out;
}

void makeDirs(const std::string& path) {
    for (size_t i = 1; i <= path.size(); i++)
        if (i == path.size() || path[i] == '/') mkdir(path.substr(0, i).c_str(), 0755);
}

bool writeFile(const std::string& path, const std::string& data) {
    makeDirs(path.substr(0, path.find_last_of('/')));
    FILE* f = fopen(path.c_str(), "wb");
    if (!f) return false;
    bool ok = fwrite(data.data(), 1, data.size(), f) == data.size();
    return fclose(f) == 0 && ok;
}

// Отладочный лаз: строки KEY=VALUE из Documents/medecomp.env (как на Android)
void loadEnvFile(const std::string& path) {
    const std::string env = readFile(path);
    for (size_t pos = 0; pos < env.size();) {
        size_t end = env.find('\n', pos);
        std::string line = env.substr(pos, end == std::string::npos ? std::string::npos : end - pos);
        pos = end == std::string::npos ? env.size() : end + 1;
        while (!line.empty() && (line.back() == '\r' || line.back() == ' ')) line.pop_back();
        size_t eq = line.find('=');
        if (line.empty() || line[0] == '#' || eq == std::string::npos || eq == 0) continue;
        setenv(line.substr(0, eq).c_str(), line.substr(eq + 1).c_str(), 1);
    }
}

std::string bundleDir() {
    static const std::string dir = [NSBundle mainBundle].bundlePath.UTF8String;
    return dir;
}

// Данные — в Documents: папка видна в приложении «Файлы» (UIFileSharingEnabled),
// поэтому копию игры можно просто переложить туда по AirDrop, без диалога выбора
__attribute__((constructor(101))) void dataDirBeforeMain() {
    const char* home = getenv("HOME");  // iOS: корень песочницы приложения
    if (!home || !*home) return;
    const std::string docs = std::string(home) + "/Documents";
    mkdir(docs.c_str(), 0755);
    loadEnvFile(docs + "/medecomp.env");
    if (getenv("MEDECOMP_DATA")) return;
    setenv("MEDECOMP_DATA", docs.c_str(), 0);
    setenv("HOME", docs.c_str(), 0);
}

void logToFile(const std::string& path) {
    if (getenv("MEDECOMP_LOG_FILE")) return;
    setenv("MEDECOMP_LOG_FILE", "-", 1);
    rename(path.c_str(), (path.substr(0, path.rfind('.')) + ".prev.log").c_str());
    FILE* f = fopen(path.c_str(), "w");
    if (!f) return;
    dup2(fileno(f), 1);
    dup2(fileno(f), 2);
    fclose(f);
    setvbuf(stdout, nullptr, _IOLBF, 0);
    setenv("MEDECOMP_LOG_FILE", path.c_str(), 1);
}

void fontConfig(const std::string& dir, const std::string& fonts, const std::string& cache) {
    // Системные шрифты iOS из песочницы недоступны — fontconfig знает только шрифты сборки
    const std::string conf = dir + "/fonts.conf";
    writeFile(conf, "<?xml version=\"1.0\"?>\n<!DOCTYPE fontconfig SYSTEM \"urn:fontconfig:fonts.dtd\">\n"
                    "<fontconfig>\n  <dir>" + fonts + "</dir>\n"
                    "  <cachedir>" + cache + "</cachedir>\n</fontconfig>\n");
    setenv("FONTCONFIG_FILE", conf.c_str(), 1);
}

std::string findGame(const std::string& dir) {
    std::string found;
    if (DIR* d = opendir(dir.c_str())) {
        while (dirent* e = readdir(d)) {
            std::string name = e->d_name;
            size_t n = name.size();
            if (n > 4 && (name.compare(n - 4, 4, ".ipa") == 0 || name.compare(n - 4, 4, ".app") == 0)) {
                found = dir + "/" + name;
                break;
            }
        }
        closedir(d);
    }
    return found;
}

UIWindow* keyWindow() {
    UIWindow* fallback = nil;
    for (UIScene* scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow* w in ((UIWindowScene*)scene).windows) {
            if (w.isKeyWindow) return w;
            if (!fallback) fallback = w;
        }
    }
    return fallback;
}

UIViewController* topController() {
    UIViewController* root = keyWindow().rootViewController;
    while (root.presentedViewController) root = root.presentedViewController;
    return root;
}

std::string shortMessage(NSError* error) {
    std::string message = error.localizedDescription.length
                              ? std::string(error.localizedDescription.UTF8String)
                              : std::string(error.domain.UTF8String ?: "error");
    return message.size() > 120 ? message.substr(0, 120) : message;
}

}  // namespace
}  // namespace platform
}  // namespace port

// Выбор файла/папки: диалог показывается в главном потоке, рабочий поток выбора
// (file_dialog.cpp) опрашивает результат — та же схема, что pickFile/pickedFile на Android.
@interface MedecompPicker : NSObject <UIDocumentPickerDelegate>
@end

@implementation MedecompPicker

- (void)documentPicker:(UIDocumentPickerViewController*)controller didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls {
    using namespace port::platform;
    NSURL* url = urls.firstObject;
    if (!url) {
        s_pickResult = "-";
        s_pickState = 2;
        return;
    }
    if (s_pickFolder) {
        NSError* error = nil;
        // Варианты *WithSecurityScope есть только в macOS: на iOS закладка документа/папки
        // из picker'а несёт security scope неявно, доступ открывается при разрешении закладки
        NSData* bookmark = [url bookmarkDataWithOptions:0 includingResourceValuesForKeys:nil relativeToURL:nil
                                                  error:&error];
        s_pickResult = bookmark ? std::string([bookmark base64EncodedStringWithOptions:0].UTF8String)
                                : std::string("-");
        s_pickState = 2;
        return;
    }
    NSString* dir = [NSString stringWithUTF8String:s_pickDir.c_str()];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        std::string result = "-";
        @autoreleasepool {
            BOOL scoped = [url startAccessingSecurityScopedResource];
            NSString* name = url.lastPathComponent.length ? url.lastPathComponent : @"game.ipa";
            name = [[name stringByReplacingOccurrencesOfString:@"/" withString:@"_"]
                stringByReplacingOccurrencesOfString:@"\\" withString:@"_"];
            NSFileManager* fm = NSFileManager.defaultManager;
            [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
            NSString* part = [dir stringByAppendingPathComponent:[name stringByAppendingString:@".part"]];
            NSString* done = [dir stringByAppendingPathComponent:name];
            [fm removeItemAtPath:part error:nil];
            NSError* error = nil;
            if ([fm copyItemAtURL:url toURL:[NSURL fileURLWithPath:part] error:&error]) {
                [fm removeItemAtPath:done error:nil];
                if ([fm moveItemAtPath:part toPath:done error:nil]) result = std::string(done.UTF8String);
                else [fm removeItemAtPath:part error:nil];
            }
            if (scoped) [url stopAccessingSecurityScopedResource];
        }
        port::platform::s_pickResult = result;
        port::platform::s_pickState = 2;
    });
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController*)controller {
    port::platform::s_pickResult = "-";
    port::platform::s_pickState = 2;
}

@end

namespace port {
namespace platform {
namespace {

MedecompPicker* s_picker;  // делегат живёт от выбора до выбора

void presentPicker(UTType* type) {
    dispatch_async(dispatch_get_main_queue(), ^{
        @autoreleasepool {
            UIViewController* root = topController();
            if (!root) {
                s_pickResult = "-";
                s_pickState = 2;
                return;
            }
            UIDocumentPickerViewController* picker =
                [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[ type ]];
            picker.delegate = s_picker;
            picker.allowsMultipleSelection = NO;
            picker.shouldShowFileExtensions = YES;
            [root presentViewController:picker animated:YES completion:nil];
        }
    });
}

std::string waitPick() {
    while (s_pickState == 1) usleep(100 * 1000);
    std::string out = s_pickResult;
    s_pickState = 0;
    s_pickResult.clear();
    return out == "-" ? std::string() : out;
}

}  // namespace

void iosStartup() {
    const std::string files = port::files::dataDir();
    setenv("MEDECOMP_DATA", files.c_str(), 0);
    setenv("HOME", files.c_str(), 0);
    const std::string bundle = bundleDir();
    SDL_SetHint(SDL_HINT_ORIENTATIONS, "LandscapeLeft LandscapeRight");
    SDL_SetHint(SDL_HINT_MOUSE_TOUCH_EVENTS, "0");
    SDL_SetHint(SDL_HINT_ACCELEROMETER_AS_JOYSTICK, "0");
    SDL_SetHint(SDL_HINT_IOS_HIDE_HOME_INDICATOR, "1");
    logToFile(files + "/medecomp.log");
    fontConfig(files, bundle + "/fonts", files + "/fontconfig");
    // OpenAL Soft (CoreAudio-бэкенд) не активирует AVAudioSession, а SDL мы инициализируем без
    // SDL_INIT_AUDIO — на устройстве AudioOutputUnitStart без активной сессии не стартует
    // (симулятор этого не проверяет). SoloAmbient — категория по умолчанию: глушит чужой звук,
    // уважает переключатель беззвучного режима
    NSError* audioError = nil;
    AVAudioSession* session = AVAudioSession.sharedInstance;
    [session setCategory:AVAudioSessionCategorySoloAmbient mode:AVAudioSessionModeDefault options:0
                   error:&audioError];
    [session setActive:YES error:&audioError];
    if (audioError) fprintf(stderr, "medecomp: аудио-сессия: %s\n", shortMessage(audioError).c_str());
    if (port::files::stat(bundle + "/cacert.pem").exists)
        setenv("SSL_CERT_FILE", (bundle + "/cacert.pem").c_str(), 0);
    if (chdir(bundle.c_str()) != 0) fprintf(stderr, "medecomp: в пакет не войти: %s\n", bundle.c_str());
    std::string game = settings::get("game");
    struct stat st;
    if (!game.empty() && stat(game.c_str(), &st) != 0) game.clear();
    if (game.empty()) game = findGame(files + "/game");
    if (game.empty()) game = findGame(files);
    if (!game.empty() && !getenv("MEDECOMP_GAME")) setenv("MEDECOMP_GAME", game.c_str(), 1);
    fprintf(stderr, "medecomp: данные — %s\n", files.c_str());
}

int iosDisplayRotation() {
    // Соответствие поворотам Android (Surface.ROTATION_*): ROTATION_90 — устройство повёрнуто против
    // часовой, кнопка «Домой» справа; в UIInterfaceOrientation это LandscapeLeft (у UIDeviceOrientation
    // наоборот). Сенсор SDL (CoreMotion) отдаёт ускорение в системе устройства, как и на Android.
    __block int rotation = 0;
    void (^read)(void) = ^{
        switch (keyWindow().windowScene.interfaceOrientation) {
        case UIInterfaceOrientationLandscapeLeft: rotation = 1; break;
        case UIInterfaceOrientationPortraitUpsideDown: rotation = 2; break;
        case UIInterfaceOrientationLandscapeRight: rotation = 3; break;
        default: rotation = 0; break;
        }
    };
    if (NSThread.isMainThread) read();
    else dispatch_sync(dispatch_get_main_queue(), read);
    return rotation;
}

void iosWindowInsets(int* left, int* top, int* right, int* bottom) {
    *left = *top = *right = *bottom = 0;
    @autoreleasepool {
        UIWindow* w = keyWindow();
        if (!w) return;
        const UIEdgeInsets i = w.safeAreaInsets;
        const double scale = w.screen ? w.screen.scale : 1.0;
        *left = int(i.left * scale + 0.5);
        *top = int(i.top * scale + 0.5);
        *right = int(i.right * scale + 0.5);
        *bottom = int(i.bottom * scale + 0.5);
    }
}

float iosDensity() {
    @autoreleasepool {
        UIWindow* w = keyWindow();
        return float(w && w.screen ? w.screen.scale : UIScreen.mainScreen.scale);
    }
}

std::string iosPickFile(const std::string& dir, const char* mime) {
    @autoreleasepool {
        s_pickDir = dir;
        s_pickFolder = false;
        s_pickResult.clear();
        s_pickState = 1;
        if (!s_picker) s_picker = [MedecompPicker new];
        // Базовые типы — глобальные константы UTCoreTypes.h (UTType.item/.png — имена Swift)
        presentPicker(mime && strcmp(mime, "image/png") == 0 ? UTTypePNG : UTTypeItem);
        return waitPick();
    }
}

std::string iosPickFolder() {
    @autoreleasepool {
        s_pickFolder = true;
        s_pickResult.clear();
        s_pickState = 1;
        if (!s_picker) s_picker = [MedecompPicker new];
        presentPicker(UTTypeFolder);
        return waitPick();
    }
}

// Прямой перенос GameActivity.syncTextureFolder: обход выбранной папки (глубина ≤ 8),
// копирование изменившихся PNG, удаление пропавших по манифесту «.folder»
std::string iosSyncTextures(const std::string& bookmark, const std::string& dir) {
    @autoreleasepool {
        if (bookmark.empty()) return "error:no folder";
        NSData* data = [[NSData alloc] initWithBase64EncodedString:[NSString stringWithUTF8String:bookmark.c_str()]
                                                          options:NSDataBase64DecodingIgnoreUnknownCharacters];
        if (!data) return "error:bad folder";
        BOOL stale = NO;
        NSError* error = nil;
        NSURL* root = [NSURL URLByResolvingBookmarkData:data
                                                options:NSURLBookmarkResolutionWithoutUI
                                          relativeToURL:nil
                                    bookmarkDataIsStale:&stale
                                                  error:&error];
        if (!root) return "error:bad folder";
        if (![root startAccessingSecurityScopedResource]) return "denied";
        const std::string out = [root, &dir]() -> std::string {
            NSFileManager* fm = NSFileManager.defaultManager;
            NSString* dest = [NSString stringWithUTF8String:dir.c_str()];
            BOOL isDir = NO;
            if (![fm fileExistsAtPath:dest isDirectory:&isDir] || !isDir)
                if (![fm createDirectoryAtPath:dest withIntermediateDirectories:YES attributes:nil error:nil])
                    return "error:no textures folder";
            const std::string name = root.lastPathComponent.length ? std::string(root.lastPathComponent.UTF8String) : std::string();
            const std::string path = root.path.length ? std::string(root.path.UTF8String) : std::string();
            struct Entry {
                NSURL* url;
                std::string name;
                long long size;
                double modified;
            };
            std::vector<Entry> entries;
            std::set<std::string> taken;
            NSArray* keys = @[ NSURLIsDirectoryKey, NSURLFileSizeKey, NSURLContentModificationDateKey ];
            NSDirectoryEnumerator* en = [fm enumeratorAtURL:root
                                 includingPropertiesForKeys:keys
                                                    options:NSDirectoryEnumerationSkipsHiddenFiles
                                               errorHandler:nil];
            for (NSURL* url in en) {
                if (en.level > 8) continue;
                NSDictionary* values = [url resourceValuesForKeys:keys error:nil];
                if (!values || [values[NSURLIsDirectoryKey] boolValue]) continue;
                NSString* display = url.lastPathComponent;
                if (!display.length) continue;
                if (![display.pathExtension.lowercaseString isEqualToString:@"png"]) continue;
                std::string flat = std::string(display.UTF8String);
                for (char& c : flat)
                    if (c == '/' || c == '\\') c = '_';
                if (flat.empty() || flat[0] == '.' || !taken.insert(flat).second) continue;
                NSDate* date = values[NSURLContentModificationDateKey];
                entries.push_back({url, flat, [values[NSURLFileSizeKey] longLongValue],
                                   date ? [date timeIntervalSince1970] : 0.0});
            }
            std::set<std::string> names;
            for (const Entry& e : entries) names.insert(e.name);
            int copied = 0;
            for (const Entry& e : entries) {
                NSString* fileName = [NSString stringWithUTF8String:e.name.c_str()];
                NSString* file = [dest stringByAppendingPathComponent:fileName];
                if (NSDictionary* attrs = [fm attributesOfItemAtPath:file error:nil]) {
                    long long size = [attrs fileSize];
                    double mtime = [attrs[NSFileModificationDate] timeIntervalSince1970];
                    if (size == e.size && (e.modified <= 0 || mtime >= e.modified)) continue;
                }
                NSString* part = [dest stringByAppendingPathComponent:[fileName stringByAppendingString:@".part"]];
                [fm removeItemAtPath:part error:nil];
                NSError* copyError = nil;
                if (![fm copyItemAtURL:e.url toURL:[NSURL fileURLWithPath:part] error:&copyError])
                    return "error:" + shortMessage(copyError);
                [fm removeItemAtPath:file error:nil];
                if (![fm moveItemAtPath:part toPath:file error:nil]) {
                    [fm removeItemAtPath:part error:nil];
                    return "error:rename " + e.name;
                }
                if (e.modified > 0)
                    [fm setAttributes:@{NSFileModificationDate : [NSDate dateWithTimeIntervalSince1970:e.modified]}
                         ofItemAtPath:file
                                error:nil];
                copied++;
            }
            const std::string manifest = dir + "/.folder";
            const std::string old = readFile(manifest);
            for (size_t pos = 0; pos < old.size();) {
                size_t end = old.find('\n', pos);
                std::string line = old.substr(pos, end == std::string::npos ? std::string::npos : end - pos);
                pos = end == std::string::npos ? old.size() : end + 1;
                if (line.empty() || names.count(line)) continue;
                remove((dir + "/" + line).c_str());
            }
            std::string text;
            for (const std::string& one : names) text += one + "\n";
            writeFile(manifest, text);
            return "ok\t" + name + "\t" + path + "\t" + std::to_string(copied) + "\t" +
                   std::to_string(entries.size());
        }();
        [root stopAccessingSecurityScopedResource];
        return out;
    }
}

std::string iosShareFile(const std::string& path, const std::string& name) {
    // Аналог androidSaveToDownloads: экспорт копируется в Documents/exports —
    // папка видна в приложении «Файлы» (UIFileSharingEnabled), оттуда файл
    // можно отправить куда угодно. Лист «Поделиться» не показываем: экспорт
    // бывает массовым (текстуры всех скинов) и диалог встал бы в очередь.
    const std::string dir = port::files::dataDir() + "/exports";
    const std::string dest = dir + "/" + name;
    if (path != dest) {
        const std::string data = readFile(path);
        if (data.empty() || !writeFile(dest, data)) return std::string();
    }
    return "Files/" MEDECOMP_PORT_NAME "/exports/" + name;
}

// iOS не может перезапустить свой процесс: appRestart() лишь взводит флаг,
// по которому внешний цикл main() начинает новую сессию (как web делает через JS)
void appRestart() { s_restart = true; }

bool takeRestartRequest() { return s_restart.exchange(false); }

}  // namespace platform
}  // namespace port

// Настоящая точка входа. SDL2 для iOS запускает игру через SDL_UIKitRunApp:
// main() из main.cpp макросом SDL_main.h становится SDL_main (обёрнутый циклом сеансов).
// Объявляем вручную и не включаем SDL.h, чтобы этот main макросом не заменялся.
extern "C" int SDL_main(int argc, char** argv);
extern "C" int SDL_UIKitRunApp(int argc, char* argv[], int (*mainFunction)(int, char**));

int main(int argc, char** argv) {
    // Приоритет конструктора ld-prime не соблюдает (порядок — порядок объектов в ссылке), поэтому
    // окружение выставляется и здесь явно, до SDL; повторный вызов безвреден (setenv без перезаписи)
    port::platform::dataDirBeforeMain();
    @autoreleasepool {
        return SDL_UIKitRunApp(argc, argv, SDL_main);
    }
}

#endif  // MEDECOMP_IOS
