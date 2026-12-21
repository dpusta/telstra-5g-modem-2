#include <linux/module.h>
#include <linux/sched/debug.h>
#include <linux/sched/signal.h>
void connectivity_export_show_stack(struct task_struct *tsk, unsigned long *sp)
{
    show_stack(tsk, sp, KERN_INFO);
}
EXPORT_SYMBOL(connectivity_export_show_stack);
void connectivity_export_dump_thread_state(const char *name)
{
    struct task_struct *t, *p;
    if (!name || !*name) return;
    rcu_read_lock();
    for_each_process_thread(p,t) {
        char comm[TASK_COMM_LEN];
        get_task_comm(comm,t);
        if (!strcmp(comm,name)) sched_show_task(t);
    }
    rcu_read_unlock();
}
EXPORT_SYMBOL(connectivity_export_dump_thread_state);
