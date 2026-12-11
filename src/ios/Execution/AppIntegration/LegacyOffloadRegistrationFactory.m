/**
 * [INPUT]: depends on NativeOffloads handler symbols exported by workers 19-21 and MinisLegacyOffloadBindingRegistry from the app Swift module
 * [OUTPUT]: provides central catalog capture and legacy iSH registration entry points
 * [POS]: Objective-C ABI bridge inside src/ios/Execution; it is the only source that enumerates concrete legacy handler symbols
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
#import "LegacyOffloadRegistrationFactory.h"
#import "Minis-Swift.h"

#import "FFmpegOffload.h"
#import "CalendarOffload.h"
#import "LocationOffload.h"
#import "WeatherOffload.h"
#import "VisionOffload.h"
#import "OpenOffload.h"
#import "ClipboardOffload.h"
#import "HealthKitOffload.h"
#import "PhotosOffload.h"
#import "MapsOffload.h"
#import "NLPOffload.h"
#import "AlarmOffload.h"
#import "MediaOffload.h"
#import "SpeakOffload.h"
#import "SpeechOffload.h"
#import "DeviceOffload.h"
#import "HomeKitOffload.h"
#import "NotificationOffload.h"
#import "PlayerOffload.h"
#import "ModelUseOffload.h"
#import "RemindersOffload.h"
#import "BluetoothOffload.h"
#import "NFCOffload.h"
#import "SessionsOffload.h"
#import "ScheduledOffload.h"
#import "BrowserUseOffload.h"
#import "ConfigOffload.h"
#import "DebugOffload.h"

@implementation MinisLegacyOffloadRegistrationFactory

#define NOFF_CAPTURE(command_name, handler_symbol, abort_symbol) \
    do { \
        [MinisLegacyOffloadBindingRegistry registerCommand:(command_name) \
                                                   handler:(void *)(handler_symbol) \
                                              abortHandler:(void *)(abort_symbol)]; \
        count += 1; \
    } while (0)

+ (NSNumber *)registerAllAndReturnCount {
    int count = 0;
    NOFF_CAPTURE(@"ffmpeg", ffmpeg_handler, ffmpeg_abort_requested);
    NOFF_CAPTURE(@"apple-calendar", calendar_handler, NULL);
    NOFF_CAPTURE(@"apple-location", location_handler, NULL);
    NOFF_CAPTURE(@"apple-weather", weather_handler, NULL);
    NOFF_CAPTURE(@"apple-vision", vision_handler, NULL);
    NOFF_CAPTURE(@"apple-open", open_handler, NULL);
    NOFF_CAPTURE(@"apple-clipboard", clipboard_handler, NULL);
    NOFF_CAPTURE(@"apple-healthkit", healthkit_handler, NULL);
    NOFF_CAPTURE(@"apple-photos", photos_handler, NULL);
    NOFF_CAPTURE(@"apple-maps", maps_handler, NULL);
    NOFF_CAPTURE(@"apple-nlp", nlp_handler, NULL);
    NOFF_CAPTURE(@"apple-alarm", alarm_handler, NULL);
    NOFF_CAPTURE(@"apple-media", media_handler, NULL);
    NOFF_CAPTURE(@"apple-speak", speak_handler, NULL);
    NOFF_CAPTURE(@"apple-speech", speech_handler, NULL);
    NOFF_CAPTURE(@"apple-device", device_handler, NULL);
    NOFF_CAPTURE(@"apple-homekit", homekit_handler, NULL);
    NOFF_CAPTURE(@"apple-notification", notification_handler, NULL);
    NOFF_CAPTURE(@"apple-player", player_handler, NULL);
    NOFF_CAPTURE(@"minis-model-use", model_use_handler, NULL);
    NOFF_CAPTURE(@"apple-reminders", reminders_handler, NULL);
    NOFF_CAPTURE(@"apple-bluetooth", bluetooth_handler, bluetooth_abort_requested);
    NOFF_CAPTURE(@"apple-nfc", nfc_handler, NULL);
    NOFF_CAPTURE(@"minis-sessions-cli", sessions_handler, NULL);
    NOFF_CAPTURE(@"minis-scheduled", scheduled_handler, NULL);
    NOFF_CAPTURE(@"minis-browser-use", browser_use_handler, NULL);
    NOFF_CAPTURE(@"minis-config", config_handler, NULL);
    NOFF_CAPTURE(@"minis-debug", debug_handler, NULL);
#if DEBUG
    NOFF_CAPTURE(@"minis-hangtest", hangtest_handler, hangtest_abort_requested);
#endif
    return @(count);
}

+ (NSNumber *)registerAllLegacyISHAndReturnCount {
    int count = 0;
    ffmpeg_offload_register(); count++;
    calendar_offload_register(); count++;
    location_offload_register(); count++;
    weather_offload_register(); count++;
    vision_offload_register(); count++;
    open_offload_register(); count++;
    clipboard_offload_register(); count++;
    healthkit_offload_register(); count++;
    photos_offload_register(); count++;
    maps_offload_register(); count++;
    nlp_offload_register(); count++;
    alarm_offload_register(); count++;
    media_offload_register(); count++;
    speak_offload_register(); count++;
    speech_offload_register(); count++;
    device_offload_register(); count++;
    homekit_offload_register(); count++;
    notification_offload_register(); count++;
    player_offload_register(); count++;
    model_use_offload_register(); count++;
    reminders_offload_register(); count++;
    bluetooth_offload_register(); count++;
    nfc_offload_register(); count++;
    sessions_offload_register(); count++;
    scheduled_offload_register(); count++;
    browser_use_offload_register(); count++;
    config_offload_register(); count++;
    debug_offload_register(); count++;
    return @(count);
}

@end
