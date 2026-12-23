program balance_test
  use balance, only: total
  implicit none
  if (total() /= 42) error stop "wrong balance"
end program balance_test
