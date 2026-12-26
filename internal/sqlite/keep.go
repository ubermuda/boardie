package sqlite

import (
	"context"
	"database/sql/driver"
)

// keeping opens connections that keep their prepared queries. SQLite takes
// longer to prepare most of ours than to run them. There are only as many as
// the code has, because none is put together from what someone typed.
type keeping struct{ driver.Connector }

func (k keeping) Connect(ctx context.Context) (driver.Conn, error) {
	c, err := k.Connector.Connect(ctx)
	if err != nil {
		return nil, err
	}
	return &conn{c.(driverConn), map[string]driver.Stmt{}}, nil
}

// driverConn is all that a connection of the driver can do. Without it, some of
// that would be hidden from database/sql, such as stopping when a context ends.
type driverConn interface {
	driver.Conn
	driver.ConnBeginTx
	driver.ConnPrepareContext
	driver.ExecerContext
	driver.QueryerContext
	driver.Pinger
	driver.SessionResetter
	driver.Validator
}

// conn needs no lock: database/sql uses a connection for one thing at a time.
type conn struct {
	driverConn
	kept map[string]driver.Stmt // those that aren't running
}

// take returns the prepared query, for the caller to give back. When it is
// running already, that is another one, so neither gets the other's rows.
func (c *conn) take(ctx context.Context, q string) (driver.Stmt, error) {
	if s, ok := c.kept[q]; ok {
		delete(c.kept, q)
		return s, nil
	}
	return c.PrepareContext(ctx, q)
}

func (c *conn) giveBack(q string, s driver.Stmt) {
	if _, ok := c.kept[q]; ok {
		s.Close()
		return
	}
	c.kept[q] = s
}

func (c *conn) ExecContext(ctx context.Context, q string, args []driver.NamedValue) (driver.Result, error) {
	if len(args) == 0 { // such as the migrations, which run once
		return c.driverConn.ExecContext(ctx, q, args)
	}
	s, err := c.take(ctx, q)
	if err != nil {
		return nil, err
	}
	defer c.giveBack(q, s)
	return s.(driver.StmtExecContext).ExecContext(ctx, args)
}

func (c *conn) QueryContext(ctx context.Context, q string, args []driver.NamedValue) (driver.Rows, error) {
	s, err := c.take(ctx, q)
	if err != nil {
		return nil, err
	}
	r, err := s.(driver.StmtQueryContext).QueryContext(ctx, args)
	if err != nil {
		c.giveBack(q, s)
		return nil, err
	}
	return &rows{r.(driverRows), func() { c.giveBack(q, s) }}, nil
}

func (c *conn) Close() error {
	for _, s := range c.kept {
		s.Close()
	}
	return c.driverConn.Close()
}

type driverRows interface {
	driver.Rows
	driver.RowsColumnTypeDatabaseTypeName // for copying to another database
}

type rows struct {
	driverRows
	done func()
}

func (r *rows) Close() error {
	defer r.done()
	return r.driverRows.Close()
}
