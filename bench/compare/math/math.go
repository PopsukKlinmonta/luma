package main

import "fmt"

func isPrime(n int64) int64 {
	if n < 2 {
		return 0
	}
	if n == 2 {
		return 1
	}
	if n%2 == 0 {
		return 0
	}
	var d int64 = 3
	for d*d <= n {
		if n%d == 0 {
			return 0
		}
		d += 2
	}
	return 1
}

func benchPrimes(limit int64) int64 {
	var count int64
	for n := int64(2); n <= limit; n++ {
		if isPrime(n) == 1 {
			count++
		}
	}
	return count
}

func fib(n int64) int64 {
	if n <= 1 {
		return n
	}
	return fib(n-1) + fib(n-2)
}

func collatzSteps(start int64) int64 {
	n := start
	var steps int64
	for n > 1 {
		if n%2 == 0 {
			n /= 2
		} else {
			n = 3*n + 1
		}
		steps++
	}
	return steps
}

func benchCollatz(limit int64) int64 {
	var total int64
	for i := int64(1); i <= limit; i++ {
		total += collatzSteps(i)
	}
	return total
}

func gcd(a, b int64) int64 {
	for b != 0 {
		a, b = b, a%b
	}
	return a
}

func benchGcd(n int64) int64 {
	var total int64
	for i := int64(1); i <= n; i++ {
		for j := int64(1); j <= n; j++ {
			total += gcd(i, j)
		}
	}
	return total
}

func modPow(baseIn, expIn, modVal int64) int64 {
	var result int64 = 1
	base := baseIn % modVal
	exp := expIn
	for exp > 0 {
		if exp%2 == 1 {
			result = (result * base) % modVal
		}
		base = (base * base) % modVal
		exp /= 2
	}
	return result
}

func benchModPow(count int64) int64 {
	const modVal int64 = 1000000007
	var total int64
	for i := int64(1); i <= count; i++ {
		total = (total + modPow(i+2, i+10, modVal)) % modVal
	}
	return total
}

func main() {
	r1 := benchPrimes(200000)
	r2 := fib(34)
	r3 := benchCollatz(200000)
	r4 := benchGcd(600)
	r5 := benchModPow(300000)

	fmt.Printf("primes(200000): %d\n", r1)
	fmt.Printf("fib(34): %d\n", r2)
	fmt.Printf("collatz(200000): %d\n", r3)
	fmt.Printf("gcd_sum(600): %d\n", r4)
	fmt.Printf("mod_pow(300000): %d\n", r5)
	fmt.Printf("checksum: %d\n", r1+r2+r3+r4+r5)
}
