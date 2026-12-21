# os_mon is no app of the runner's (`LoopyardRunner.OS.per_cpu/0`): the packed
# program loads it beside the kernel; a test run puts it on the path the same way.
Mix.ensure_application!(:os_mon)
ExUnit.start()
