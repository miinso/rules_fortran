module balance
  use entries, only: expense, income
  implicit none
contains
  integer function total()
    total = income - expense
  end function total
end module balance
