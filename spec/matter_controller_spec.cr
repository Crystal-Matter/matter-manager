require "./spec_helper"

describe App::MatterController do
  it "lets several bridges have a client open at once" do
    dir = File.tempname("mm-matter")
    Dir.mkdir_p(dir)
    controller = App::MatterController.new(File.join(dir, "matter.yml"))
    # what commissioning the first bridge leaves behind: the manager's controller Node ID
    controller.store.reserve_unsecured_message_counters_for(0x1234_5678_u64, 16_u32)

    first = controller.new_client
    # one client per bridge, the second used to fail with "A Client already owns
    # this fixed source Node ID with another counter"
    second = controller.new_client
    first.transport.should_not eq(second.transport)
    first.transport.message_counter.should be(second.transport.message_counter)
  ensure
    second.try &.close
    first.try &.close
    controller.try &.store.backend.close
    FileUtils.rm_rf(dir) if dir
  end
end
