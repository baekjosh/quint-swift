module BankAccount {
  var balance: int
  var frozen: bool

  action init = all {
    balance' = 0,
    frozen' = false,
  }

  action deposit = {
    nondet depositAmount = oneOf(1.to(100))
    all {
      not(frozen),
      balance' = balance + depositAmount,
      frozen' = frozen,
    }
  }

  action withdraw = {
    nondet withdrawAmount = oneOf(1.to(100))
    all {
      not(frozen),
      withdrawAmount <= balance,
      balance' = balance - withdrawAmount,
      frozen' = frozen,
    }
  }

  action freeze = all {
    not(frozen),
    balance' = balance,
    frozen' = true,
  }

  action unfreeze = all {
    frozen,
    balance' = balance,
    frozen' = false,
  }

  action step = any {
    deposit,
    withdraw,
    freeze,
    unfreeze,
  }

  val nonNegativeBalance = balance >= 0
}
