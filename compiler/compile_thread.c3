module c3slc;
import std::thread;

faultdef THREAD_NOT_STARTED;

<* The stack size of the thread that compiles (architecture, section 9). The thread reserves it, and the system
   commits only the pages that the compile uses. *>
const sz COMPILE_STACK_SIZE = 128 * 1024 * 1024;

<* The size of the first block of the temporary allocator of the thread that compiles. *>
const sz COMPILE_TEMP_SIZE = 256 * 1024;

alias CompileWork = fn void(void* data);

struct CompileThread @private {
    CompileWork work;
    void* data;
}

<* Run `work(data)` on a new thread with a stack of COMPILE_STACK_SIZE bytes and its own temporary allocator, and
   wait for it. The compiler recurses on the nesting of the source, so it does not depend on the stack of the
   caller's thread. `data` stays with the caller: the caller waits, so the two threads never use it at once.
   @return "Nothing, or THREAD_NOT_STARTED when the system cannot start the thread." *>
fn void? run_on_compile_thread(CompileWork work, void* data) {
    CompileThread job = { work, data };
    Thread thread;
    if (catch thread.create(&compile_thread_main, &job, { .stack_size = COMPILE_STACK_SIZE })) {
        return THREAD_NOT_STARTED~;
    }
    (void)thread.join();
}

fn int compile_thread_main(void* arg) @private {
    CompileThread* job = arg;
    @pool_init(mem, COMPILE_TEMP_SIZE) {
        job.work(job.data);
    };
    return 0;
}
