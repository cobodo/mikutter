# -*- coding: utf-8 -*-

module Mainloop
  TICK_MAX = 20
  TICK_MIN = 2
  # GTKとDelayerのどちらかが忙しくても、もう一方が止まらないように、この時間（秒）を超えたら交代する
  GTK_TIME_LIMIT = 0.05
  DELAYER_TIME_LIMIT = 0.01

  def mainloop
    @exit_flag = false
    catch(:__exit_mikutter) do
      tick = TICK_MAX
      loop do
        if tick > TICK_MIN
          tick -= 1
        end
        # ユーザの操作がDelayerのジョブの後回しにならないように、溜まっているイベントを先に処理する
        run_while(GTK_TIME_LIMIT, -> { Gtk.events_pending? }) do
          tick = TICK_MAX + 1
          Gtk.main_iteration
        end
        # delayを指定したDelayerは、時間が来てもここで登録しないとempty?に反映されない
        Delayer.pop_reserve
        run_while(DELAYER_TIME_LIMIT, -> { !Delayer.empty? }) do
          tick = TICK_MAX + 1
          Delayer.run_once
        end
        sleep(1.0 / tick) if tick <= TICK_MAX
      end
    end
  rescue Interrupt, SystemExit => exception
    raise exception
  rescue Exception => exception # rubocop:disable Lint/RescueException
    Gtk.exception = exception
  ensure
    SerialThreadGroup.force_exit!
  end

  def exception_filter(exc)
    Gtk.exception || exc
  end

  # _condition_ が真を返す間、 _limit_ 秒を超えるまでブロックを繰り返す
  def run_while(limit, condition)
    finish = Process.clock_gettime(Process::CLOCK_MONOTONIC) + limit
    while condition.call
      yield
      throw :__exit_mikutter if @exit_flag || Gtk.exception
      break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= finish
    end
  end

  def reserve_exit
    @exit_flag = true
  end

  def exit!
    throw(:__exit_mikutter)
  end
end
