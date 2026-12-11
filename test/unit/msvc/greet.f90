subroutine greet() bind(c, name = "greet")
    implicit none
    print *, "hello"
end subroutine greet
