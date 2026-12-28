package main

import (
	"context"
	"errors"
	"fmt"
	"math"
	"strconv"

	"github.com/ubermuda/boardie/internal/app"
	"github.com/ubermuda/boardie/internal/build"
	"github.com/ubermuda/boardie/internal/config"
	"github.com/ubermuda/boardie/internal/core"
)

// seats is only for a hosted beta, see internal/beta.
func seats(ctx context.Context, args []string) error {
	wrong := errors.New("give the number of seats, such as 150, +50 for that many more, or none for no limit")
	if len(args) > 1 {
		return wrong
	}
	c, err := config.Load()
	if err != nil {
		return err
	}
	a, err := app.New(ctx, c, build.Version)
	if err != nil {
		return err
	}
	defer a.Close()
	if len(args) == 1 {
		err := a.Beta.SetSeats(ctx, func(was *int) (*int, error) {
			if args[0] == "none" {
				return nil, nil
			}
			n, err := strconv.ParseInt(args[0], 10, 32)
			if err != nil || n < 0 {
				return nil, wrong
			}
			total := int(n)
			if args[0][0] == '+' {
				if was == nil {
					return nil, errors.New("there is no limit to add to, so give the number of seats, such as 150")
				}
				total += *was
			}
			if total > math.MaxInt32 {
				return nil, wrong
			}
			return &total, nil
		})
		if err != nil {
			return err
		}
	}
	v, err := a.Beta.Seats(ctx)
	if core.KindOf(err) == core.KindNotFound {
		fmt.Println("There is no limit on how many people can come in.")
		return nil
	}
	if err != nil {
		return err
	}
	fmt.Printf("Seats: %d. In: %d. Invited: %d. Left: %d.\n", v.Total, v.In, v.Invited, v.Left())
	return nil
}
