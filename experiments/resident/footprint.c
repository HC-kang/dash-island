// Physical footprint and CPU time of a still-running benchmark child.
#include <libproc.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    struct rusage_info_v6 usage = {0};
    if (proc_pid_rusage(atoi(argv[1]), RUSAGE_INFO_V6, (rusage_info_t *)&usage)) return 1;
    mach_timebase_info_data_t timebase;
    if (mach_timebase_info(&timebase) != KERN_SUCCESS) return 1;
    double nanos = (double)timebase.numer / timebase.denom;
    printf("%.6f %.6f %.6f\n", usage.ri_phys_footprint / 1048576.0,
           usage.ri_lifetime_max_phys_footprint / 1048576.0,
           (usage.ri_user_time + usage.ri_system_time) * nanos / 1e9);
}
