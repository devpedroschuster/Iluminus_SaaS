import React from 'react';
import { Calendar, dateFnsLocalizer } from 'react-big-calendar';
import { format, parse, startOfWeek, getDay } from 'date-fns';
import { ptBR } from 'date-fns/locale';
import { ChevronLeft, ChevronRight, Calendar as CalendarIcon } from 'lucide-react';
import CartaoEvento from './CartaoEvento';
import { estiloDoEvento } from './estiloEvento';
import 'react-big-calendar/lib/css/react-big-calendar.css';
import './CalendarioGrade.css';

const localizer = dateFnsLocalizer({ format, parse, startOfWeek, getDay, locales: { 'pt-BR': ptBR } });

const formatosCalendario = {
  timeGutterFormat: 'HH:mm',
  eventTimeRangeFormat: () => '',
  agendaTimeRangeFormat: ({ start, end }, culture, loc) =>
    `${loc.format(start, 'HH:mm', culture)} - ${loc.format(end, 'HH:mm', culture)}`,
  dayHeaderFormat: 'EEEE, dd/MM',
  dayRangeHeaderFormat: ({ start, end }, culture, loc) =>
    `${loc.format(start, 'dd/MM', culture)} - ${loc.format(end, 'dd/MM', culture)}`,
};

const CustomToolbar = (toolbar) => (
  <div className="flex flex-col md:flex-row justify-between items-center mb-6 gap-4 bg-card/60 backdrop-blur-md border border-border/60 rounded-2xl p-2 shadow-sm">
    <div className="flex items-center gap-2">
      <button
        onClick={() => toolbar.onNavigate('TODAY')}
        className="px-5 py-2.5 bg-primary/10 hover:bg-primary/20 text-primary-text rounded-xl font-bold text-sm transition-all flex items-center gap-2"
      >
        <CalendarIcon size={16} />
        Hoje
      </button>
      <div className="flex gap-1 bg-muted/50 rounded-xl p-1 border border-border/50">
        <button
          onClick={() => toolbar.onNavigate('PREV')}
          className="p-2 hover:bg-background rounded-lg text-muted-foreground hover:text-foreground transition-all"
        >
          <ChevronLeft size={18} />
        </button>
        <button
          onClick={() => toolbar.onNavigate('NEXT')}
          className="p-2 hover:bg-background rounded-lg text-muted-foreground hover:text-foreground transition-all"
        >
          <ChevronRight size={18} />
        </button>
      </div>
    </div>

    <h2 className="text-xl font-black text-foreground capitalize tracking-tight">
      {toolbar.label}
    </h2>

    <div className="flex gap-1 bg-muted/50 p-1 rounded-xl border border-border/50">
      {['month', 'week', 'day'].map((view) => (
        <button
          key={view}
          onClick={() => toolbar.onView(view)}
          className={`px-5 py-2 rounded-lg text-sm font-bold transition-all ${
            toolbar.view === view
              ? 'bg-background text-foreground shadow-sm ring-1 ring-border'
              : 'text-muted-foreground hover:text-foreground hover:bg-background/50'
          }`}
        >
          {view === 'month' ? 'Mês' : view === 'week' ? 'Semana' : 'Dia'}
        </button>
      ))}
    </div>
  </div>
);

// Objeto estável (escopo de módulo) — evitar recriar a cada render, senão
// anula a memoização interna do react-big-calendar (ver ILU-47).
const CALENDAR_COMPONENTS = { toolbar: CustomToolbar, event: CartaoEvento };

// Estilo de cada evento (aula, aula destacada, fechamento): estiloEvento.js.
// ILU-47: memoizado para não recalcular a grade inteira a cada render do
// pai (Agenda.jsx tem bastante estado não relacionado — formulários,
// modais — que re-renderiza a cada tecla digitada).
const CalendarioGrade = React.memo(function CalendarioGrade({
  eventos,
  currentDate,
  setCurrentDate,
  currentView,
  setCurrentView,
  handleSelectSlot,
  handleSelectEvent,
  isAdmin = false,
  idDestacado = null,
}) {
  const eventPropGetter = React.useCallback(
    (event) => estiloDoEvento(event, idDestacado),
    [idDestacado],
  );

  return (
    <div className="h-full style-calendar-wrapper">
      <Calendar
        localizer={localizer}
        formats={formatosCalendario}
        culture="pt-BR"
        events={eventos}
        startAccessor="start"
        endAccessor="end"
        date={currentDate}
        onNavigate={setCurrentDate}
        view={currentView}
        onView={setCurrentView}
        selectable={isAdmin}
        onSelectSlot={handleSelectSlot}
        onSelectEvent={handleSelectEvent}
        eventPropGetter={eventPropGetter}
        style={{ height: '100%' }}
        components={CALENDAR_COMPONENTS}
        step={30}
        timeslots={2}
        min={new Date(0, 0, 0, 6, 0, 0)}
        max={new Date(0, 0, 0, 23, 0, 0)}
        scrollToTime={new Date(0, 0, 0, 6, 0, 0)}
      />
    </div>
  );
});

export default CalendarioGrade;