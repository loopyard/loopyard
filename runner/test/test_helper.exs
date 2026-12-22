# os_mon is no app of the runner's (`LoopyardRunner.OS.per_cpu/0`): the packed
# program loads it beside the kernel; a test run puts it on the path the same way.
Mix.ensure_application!(:os_mon)
ExUnit.start()

# Whatever a test left held by a keeper ends with the run, and so does the
# run's scratch runner folder (config/test.exs): a keeper outlives the VM
# by design, so a test run must not leave one behind.
ExUnit.after_suite(fn _ ->
  LoopyardRunner.Procs.end_all()
  File.rm_rf(LoopyardRunner.state_dir())
end)
