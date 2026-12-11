//
//  NLPOffload.h
//  MinisApp
//
//  Native offload handler for `apple-nlp` — NaturalLanguage framework.
//

#ifndef NLPOffload_h
#define NLPOffload_h

/// Legacy synchronous handler entry point, exposed non-statically for the
/// Swipterm offload migration bridge. argv follows the legacy contract and
/// includes argv[0].
int nlp_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

/// Register the apple-nlp native handler.
void nlp_offload_register(void);

#endif /* NLPOffload_h */
