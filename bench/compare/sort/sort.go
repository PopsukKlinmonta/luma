package main

import (
	"fmt"
	"math"
	"os"
)

func insertionSort(xs []int64) {
	for i := 1; i < len(xs); i++ {
		key := xs[i]
		j := i - 1
		for j >= 0 && xs[j] > key {
			xs[j+1] = xs[j]
			j--
		}
		xs[j+1] = key
	}
}

func quickSort(xs []int64, lo, hi int) {
	if lo >= hi {
		return
	}
	pivot := xs[lo+(hi-lo)/2]
	i := lo - 1
	j := hi + 1
	for {
		i++
		for xs[i] < pivot {
			i++
		}
		j--
		for xs[j] > pivot {
			j--
		}
		if i >= j {
			break
		}
		xs[i], xs[j] = xs[j], xs[i]
	}
	quickSort(xs, lo, j)
	quickSort(xs, j+1, hi)
}

func isSorted(xs []int64) bool {
	for i := 1; i < len(xs); i++ {
		if xs[i-1] > xs[i] {
			return false
		}
	}
	return true
}

func arraySumWrap(xs []int64) int64 {
	var s int64
	for _, v := range xs {
		s += v
	}
	return s
}

func arrayXor(xs []int64) int64 {
	var x int64
	for _, v := range xs {
		x ^= v
	}
	return x
}

func verifyCases() bool {
	ok := true

	small := []int64{5, 3, 8, 1, 9, 2, 7, 4, 6, 0}
	s1, x1 := arraySumWrap(small), arrayXor(small)
	insertionSort(small)
	if !isSorted(small) || arraySumWrap(small) != s1 || arrayXor(small) != x1 || small[0] != 0 || small[9] != 9 {
		ok = false
	}

	edge := []int64{0, -1, 1, math.MaxInt64, math.MinInt64, -42, 42, -1000000, 1000000, 0}
	s2, x2 := arraySumWrap(edge), arrayXor(edge)
	quickSort(edge, 0, 9)
	if !isSorted(edge) || arraySumWrap(edge) != s2 || arrayXor(edge) != x2 || edge[0] != math.MinInt64 || edge[9] != math.MaxInt64 {
		ok = false
	}

	var rev [2000]int64
	for i := 0; i < 2000; i++ {
		rev[i] = int64(2000 - i)
	}
	s3, x3 := arraySumWrap(rev[:]), arrayXor(rev[:])
	quickSort(rev[:], 0, 1999)
	if !isSorted(rev[:]) || arraySumWrap(rev[:]) != s3 || arrayXor(rev[:]) != x3 || rev[0] != 1 || rev[1999] != 2000 {
		ok = false
	}

	quickSort(rev[:], 0, 1999)
	if !isSorted(rev[:]) || rev[0] != 1 || rev[1999] != 2000 {
		ok = false
	}

	var dup [2000]int64
	for i := 0; i < 2000; i++ {
		dup[i] = 777
	}
	quickSort(dup[:], 0, 1999)
	if !isSorted(dup[:]) || dup[0] != 777 || dup[1999] != 777 {
		ok = false
	}

	return ok
}

func main() {
	edgeOk := verifyCases()
	var arr [10000]int64
	var seed int64 = 123456789
	var checksum int64
	allSorted := edgeOk

	for round := 0; round < 40; round++ {
		var sumBefore, xorBefore int64
		for i := 0; i < len(arr); i++ {
			seed = (seed*1103515245 + 12345) % 2147483648
			val := (seed % 2000001) - 1000000
			arr[i] = val
			sumBefore += val
			xorBefore ^= val
		}
		quickSort(arr[:], 0, 9999)
		if !isSorted(arr[:]) || arraySumWrap(arr[:]) != sumBefore || arrayXor(arr[:]) != xorBefore {
			allSorted = false
		}
		checksum += arr[0] + arr[5000] + arr[9999]
	}

	fmt.Printf("edge_cases_ok: %t\n", edgeOk)
	fmt.Printf("all_sorted_ok: %t\n", allSorted)
	fmt.Printf("checksum: %d\n", checksum)
	if !edgeOk || !allSorted {
		os.Exit(1)
	}
}
