#include "llama.h"

#include <arpa/inet.h>
#include <cerrno>
#include <iostream>
#include <memory>
#include <string>
#include <sys/socket.h>
#include <unistd.h>
#include <vector>

namespace {

constexpr uint32_t context_size = 2048;
constexpr uint32_t max_response = 64;
constexpr size_t max_request_bytes = 16'384;
constexpr const char * grammar = R"(
root ::= "[" (id ("," id)*)? "]"
id ::= [1-9] | [12] [0-9] | "3" [0-2]
)";

bool has_network_denial() {
    const int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        return errno == EPERM || errno == EACCES;
    }

    sockaddr_in address{};
    address.sin_len = sizeof(address);
    address.sin_family = AF_INET;
    address.sin_port = htons(9);
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    const int result = connect(fd, reinterpret_cast<sockaddr *>(&address), sizeof(address));
    const int error = errno;
    close(fd);
    return result < 0 && (error == EPERM || error == EACCES);
}

bool evaluate(llama_context * context, llama_batch_ext * batch,
              const llama_token * tokens, int32_t count, llama_pos start) {
    llama_batch_ext_clear(batch);
    for (int32_t i = 0; i < count; ++i) {
        const int32_t index = llama_batch_ext_add_token(batch, 0, tokens[i]);
        const llama_pos position = start + i;
        if (index < 0 || !llama_batch_ext_set_pos(batch, index, &position)) { return false; }
    }
    return llama_batch_ext_set_output_logits(batch, count - 1, true) &&
           llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch) == 0;
}

std::string decide(llama_context * context, const llama_model * model, const std::string & request) {
    const char * chat = llama_model_chat_template(model, nullptr);
    if (!chat) { return "[]"; }
    const llama_chat_message message{"user", request.c_str()};
    const int32_t prompt_size = llama_chat_apply_template(chat, &message, 1, true, nullptr, 0);
    if (prompt_size <= 0) { return "[]"; }

    std::vector<char> prompt(prompt_size + 1);
    if (llama_chat_apply_template(chat, &message, 1, true, prompt.data(), prompt.size()) != prompt_size) {
        return "[]";
    }

    const auto * vocab = llama_model_get_vocab(model);
    std::vector<llama_token> tokens(context_size - max_response);
    const int32_t count = llama_tokenize(vocab, prompt.data(), prompt_size, tokens.data(), tokens.size(), true, true);
    if (count <= 0) { return "[]"; }

    llama_memory_clear(llama_get_memory(context), false);
    auto batch = std::unique_ptr<llama_batch_ext, decltype(&llama_batch_ext_free)>(
        llama_batch_ext_init(context), llama_batch_ext_free);
    if (!batch || !evaluate(context, batch.get(), tokens.data(), count, 0)) { return "[]"; }

    auto sampler = std::unique_ptr<llama_sampler, decltype(&llama_sampler_free)>(
        llama_sampler_chain_init(llama_sampler_chain_default_params()), llama_sampler_free);
    auto * constrained = llama_sampler_init_grammar(vocab, grammar, "root");
    if (!constrained) { return "[]"; }
    llama_sampler_chain_add(sampler.get(), constrained);
    llama_sampler_chain_add(sampler.get(), llama_sampler_init_greedy());

    std::string response;
    for (uint32_t step = 0; step < max_response; ++step) {
        auto token = llama_sampler_sample(sampler.get(), context, -1);
        if (llama_vocab_is_eog(vocab, token)) { break; }
        char piece[32];
        const int32_t size = llama_token_to_piece(vocab, token, piece, sizeof(piece), 0, false);
        if (size <= 0) { break; }
        response.append(piece, size);
        if (response.back() == ']') { return response; }
        if (!evaluate(context, batch.get(), &token, 1, count + step)) { break; }
    }
    return "[]";
}

} // namespace

int main(int argc, char ** argv) {
    if (argc != 2) { return 1; }
    if (std::string(argv[1]) == "--probe-sandbox") { return has_network_denial() ? 0 : 1; }
    llama_log_set([](ggml_log_level, const char *, void *) {}, nullptr);
    llama_backend_init();

    {
        auto model = std::unique_ptr<llama_model, decltype(&llama_model_free)>(nullptr, llama_model_free);
        auto context = std::unique_ptr<llama_context, decltype(&llama_free)>(nullptr, llama_free);
        size_t length = 0;
        // Length-prefixed requests keep transcript text off the command line.
        while ((std::cin >> length) && std::cin.get() == '\n' && length > 0 && length <= max_request_bytes) {
            std::string request(length, '\0');
            if (!std::cin.read(request.data(), length) || request.find('\0') != std::string::npos) { break; }
            if (!model) {
                auto params = llama_model_default_params();
                params.n_gpu_layers = 0;
                model.reset(llama_model_load_from_file(argv[1], params));
                if (!model) { return 1; }
                auto settings = llama_context_default_params();
                settings.n_ctx = context_size;
                settings.n_batch = context_size;
                settings.n_ubatch = 256;
                settings.n_threads = 4;
                settings.n_threads_batch = 4;
                context.reset(llama_init_from_model(model.get(), settings));
                if (!context) { return 1; }
            }
            std::cout << decide(context.get(), model.get(), request) << '\n' << std::flush;
        }
    }
    llama_backend_free();
}
