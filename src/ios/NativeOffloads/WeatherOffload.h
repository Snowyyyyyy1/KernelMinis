//
//  WeatherOffload.h
//  MinisApp
//
//  Native offload handler for `apple-weather` — WeatherKit.
//

#ifndef WeatherOffload_h
#define WeatherOffload_h

/// Legacy synchronous handler entry point, exposed non-statically for the
/// Swipterm offload migration bridge. argv follows the legacy contract and
/// includes argv[0].
int weather_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

/// Register the apple-weather native handler.
void weather_offload_register(void);

#endif /* WeatherOffload_h */
