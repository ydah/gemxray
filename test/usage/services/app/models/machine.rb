class Machine
  include Statesman::Machine
  state :a, initial: true
end
