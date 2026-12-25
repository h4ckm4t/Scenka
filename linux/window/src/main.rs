//! Scenka's library window for COSMIC: a card for every scene, one click puts
//! it on the desktop. All the work is done by the `scenka` program next to it;
//! this one only shows its state and starts its commands.

mod tool;

use cosmic::app::{Core, Settings, Task};
use cosmic::iced::{task, Alignment, ContentFit, Length, Size};
use cosmic::prelude::*;
use cosmic::widget::{self, button, settings, text};
use cosmic::{executor, theme, Application, Element};
use std::path::PathBuf;
use tool::{Found, Order, State, Step};

const CARD: (f32, f32) = (240.0, 135.0);

fn main() -> cosmic::iced::Result {
    let settings = Settings::default().size(Size::new(1120.0, 760.0)).size_limits(cosmic::iced::Limits::NONE.min_width(420.0).min_height(360.0));
    cosmic::app::run_single_instance::<Window>(settings, Flags)
}

/// Nothing to pass: a second start only brings the open window to the front.
#[derive(Clone, Debug)]
struct Flags;

impl cosmic::app::CosmicFlags for Flags {
    type SubCommand = String;
    type Args = Vec<String>;
}

#[derive(Clone, Debug)]
enum Message {
    Loaded(Result<State, String>),
    /// A command has ended; the answer matters only when it failed.
    Done(Result<(), String>),
    Show(String),
    Wallpaper(bool),
    Autostart(bool),
    AskRemove(Option<usize>),
    Remove(String),
    CloseError,
    OpenForm,
    CloseForm,
    Address(String),
    Look,
    PickFile,
    Picked(Option<PathBuf>),
    Looked(Result<Found, String>),
    Title(String),
    From(String),
    To(String),
    Whole(bool),
    Anchor(f32),
    Add,
    Progress(Step),
    Cancel,
}

struct Window {
    core: Core,
    state: State,
    loaded: bool,
    error: Option<String>,
    removing: Option<usize>,
    form: Form,
}

/// What the "add a video" drawer holds.
#[derive(Default)]
struct Form {
    address: String,
    looking: bool,
    found: Option<Found>,
    title: String,
    from: String,
    to: String,
    whole: bool,
    /// 0 to 100: which part of the picture stays on a screen of another shape.
    anchor: f32,
    error: Option<String>,
    /// The import that is running: its last words, how far it is, and its end.
    running: Option<(String, Option<f32>, task::Handle)>,
}

impl Form {
    fn new() -> Form {
        Form { anchor: 50.0, ..Default::default() }
    }
}

impl Application for Window {
    type Executor = executor::Default;
    type Flags = Flags;
    type Message = Message;
    const APP_ID: &'static str = "io.github.h4ckm4t.Scenka";

    fn core(&self) -> &Core {
        &self.core
    }

    fn core_mut(&mut self) -> &mut Core {
        &mut self.core
    }

    fn init(core: Core, _: Flags) -> (Self, Task<Message>) {
        let mut window = Window { core, state: State::default(), loaded: false, error: None, removing: None, form: Form::new() };
        window.set_header_title("Scenka".into());
        let title = match window.core.main_window_id() {
            Some(id) => window.set_window_title("Scenka".into(), id),
            None => Task::none(),
        };
        (window, Task::batch([title, load()]))
    }

    fn header_end(&self) -> Vec<Element<'_, Message>> {
        vec![button::suggested("Dodaj film…").on_press(Message::OpenForm).into()]
    }

    fn on_escape(&mut self) -> Task<Message> {
        if self.removing.take().is_none() {
            self.core.set_show_context(false);
        }
        Task::none()
    }

    fn update(&mut self, message: Message) -> Task<Message> {
        match message {
            Message::Loaded(Ok(state)) => {
                self.state = state;
                self.loaded = true;
            }
            Message::Loaded(Err(error)) => self.error = Some(error),
            Message::Done(result) => {
                self.error = result.err();
                return load();
            }
            Message::Show(id) => {
                // The mark moves at once; loading the state afterwards corrects it.
                self.state.scene = Some(id.clone());
                return order(Order::Show(id));
            }
            Message::Wallpaper(on) => {
                self.state.running = on;
                let scene = self.state.scene.clone().unwrap_or("matrix".into());
                return order(if on { Order::Show(scene) } else { Order::Stop });
            }
            Message::Autostart(on) => {
                self.state.autostart = on;
                return order(Order::Autostart(on));
            }
            Message::AskRemove(card) => self.removing = card,
            Message::Remove(id) => {
                self.removing = None;
                return order(Order::Remove(id));
            }
            Message::CloseError => self.error = None,

            Message::OpenForm => self.core.set_show_context(true),
            Message::CloseForm => self.core.set_show_context(false),
            Message::Address(text) => {
                self.form.address = text;
                self.form.found = None;
                self.form.error = None;
            }
            Message::PickFile => return cosmic::task::future(async { Message::Picked(tool::pick_file().await) }),
            Message::Picked(None) => {}
            Message::Picked(Some(file)) => {
                self.form.address = file.to_string_lossy().into_owned();
                return self.look();
            }
            Message::Look => return self.look(),
            Message::Looked(result) => {
                self.form.looking = false;
                match result {
                    // An answer about an address that was changed in the meantime.
                    Ok(found) if found.asked != self.form.address.trim() => {}
                    Ok(found) => {
                        self.form.title = found.title.clone();
                        self.form.from.clear();
                        self.form.to.clear();
                        self.form.error = found.live.then(|| "To transmisja na żywo, a tych Scenka na Linuksie jeszcze nie odtwarza.".into());
                        self.form.found = Some(found);
                    }
                    Err(error) => self.form.error = Some(error),
                }
            }
            Message::Title(text) => self.form.title = text,
            Message::From(text) => self.form.from = text,
            Message::To(text) => self.form.to = text,
            Message::Whole(on) => self.form.whole = on,
            Message::Anchor(value) => self.form.anchor = value,
            Message::Add => return self.add(),
            Message::Progress(Step::Working(text, part)) => {
                if let Some(running) = &mut self.form.running {
                    (running.0, running.1) = (text, part);
                }
            }
            Message::Progress(Step::Finished(result)) => {
                self.form.running = None;
                match result {
                    Ok(()) => {
                        self.form = Form::new();
                        self.core.set_show_context(false);
                    }
                    Err(error) => self.form.error = Some(error),
                }
                return load();
            }
            Message::Cancel => {
                if let Some((_, _, handle)) = self.form.running.take() {
                    handle.abort();
                }
            }
        }
        Task::none()
    }

    fn view(&self) -> Element<'_, Message> {
        let space = theme::spacing();
        let mut page = widget::column::with_capacity(8).spacing(space.space_m).padding([0, space.space_m, space.space_m, space.space_m]);
        if let Some(error) = &self.error {
            page = page.push(widget::warning(error.as_str()).on_close(Message::CloseError));
        }
        page = page.push(
            settings::section()
                .add(settings::item::builder("Tapeta na pulpicie").toggler(self.state.running, Message::Wallpaper))
                .add(settings::item::builder("Uruchamiaj przy logowaniu").toggler(self.state.autostart, Message::Autostart)),
        );
        let mut group = None;
        for card in &self.state.cards {
            if group == Some(&card.group) {
                continue;
            }
            group = Some(&card.group);
            let cards = self.state.cards.iter().enumerate().filter(|(_, c)| c.group == card.group).map(|(index, _)| self.card(index)).collect();
            page = page.push(text::title4(card.group.as_str()));
            page = page.push(widget::flex_row(cards).column_spacing(space.space_s).row_spacing(space.space_s).width(Length::Fill));
        }
        if self.loaded && !self.state.cards.iter().any(|c| c.video) {
            page = page.push(text::body("Swoje filmy z dysku i z YouTube dodasz przyciskiem „Dodaj film…”."));
        }
        widget::scrollable(page).width(Length::Fill).height(Length::Fill).into()
    }

    fn dialog(&self) -> Option<Element<'_, Message>> {
        let card = self.state.cards.get(self.removing?)?;
        Some(
            widget::dialog()
                .title("Usunąć film z biblioteki?")
                .body(format!("„{}” zniknie z dysku. Możesz go potem dodać jeszcze raz.", card.title))
                .primary_action(button::destructive("Usuń").on_press(Message::Remove(card.id.clone())))
                .secondary_action(button::standard("Anuluj").on_press(Message::AskRemove(None)))
                .into(),
        )
    }

    fn context_drawer(&self) -> widget::ContextDrawer<'_, Message> {
        if !self.core.show_context() {
            return widget::context_drawer_disabled();
        }
        widget::context_drawer(self.form(), Message::CloseForm).title("Dodaj film")
    }
}

impl Window {
    fn card(&self, index: usize) -> Element<'_, Message> {
        let card = &self.state.cards[index];
        let picture: Element<_> = match &card.picture {
            Some(handle) => widget::image(handle.clone()).content_fit(ContentFit::Cover).border_radius([9.0; 4]).width(CARD.0).height(CARD.1).into(),
            None => widget::container(widget::icon::from_name("video-x-generic-symbolic").size(48)).center(Length::Fill).width(CARD.0).height(CARD.1).into(),
        };
        let shown = self.state.running && self.state.scene.as_deref() == Some(card.id.as_str());
        let picture = button::custom_image_button(picture, card.video.then_some(Message::AskRemove(Some(index))))
            .padding(0)
            .selected(shown)
            .on_press(Message::Show(card.id.clone()))
            .class(theme::Button::Image);
        widget::column::with_capacity(2)
            .push(picture)
            .push(text::body(card.title.as_str()).width(CARD.0).align_x(Alignment::Center).wrapping(cosmic::iced::core::text::Wrapping::None))
            .spacing(theme::spacing().space_xxs)
            .width(CARD.0)
            .into()
    }

    fn form(&self) -> Element<'_, Message> {
        let space = theme::spacing();
        let form = &self.form;
        let mut page = widget::column::with_capacity(10).spacing(space.space_s);
        if let Some((words, part, _)) = &form.running {
            let bar = match part {
                Some(part) => widget::determinate_linear(*part),
                None => widget::indeterminate_linear(),
            };
            return page
                .push(text::heading(form.title.as_str()))
                .push(bar.width(Length::Fill))
                .push(text::body(words.as_str()))
                .push(text::caption("Możesz zamknąć ten panel, import trwa dalej."))
                .push(button::standard("Przerwij").on_press(Message::Cancel))
                .into();
        }

        page = page.push(
            widget::text_input("https://www.youtube.com/watch?v=…", form.address.as_str())
                .label("Link albo plik")
                .on_input(Message::Address)
                .on_submit(|_| Message::Look),
        );
        let ready = !form.address.trim().is_empty() && !form.looking;
        page = page.push(
            widget::row::with_capacity(2)
                .spacing(space.space_xs)
                .push(button::standard("Wybierz plik…").on_press(Message::PickFile))
                .push(button::suggested("Sprawdź").on_press_maybe((ready && form.found.is_none()).then_some(Message::Look))),
        );
        if form.looking {
            page = page.push(widget::indeterminate_linear().width(Length::Fill));
            page = page.push(text::caption("Sprawdzam. Za pierwszym razem Scenka pobiera do tego yt-dlp i deno (80 MB)."));
        }
        if let Some(error) = &form.error {
            page = page.push(widget::warning(error.as_str()));
        }
        let Some(found) = form.found.as_ref().filter(|f| !f.live) else { return page.into() };

        page = page.push(text::caption(found.describe()));
        page = page.push(widget::text_input("", form.title.as_str()).label("Tytuł").on_input(Message::Title));
        page = page.push(
            widget::row::with_capacity(2)
                .spacing(space.space_xs)
                .push(widget::text_input("0:00", form.from.as_str()).label("Od").on_input(Message::From))
                .push(widget::text_input(tool::clock(found.duration.unwrap_or(0.0)), form.to.as_str()).label("Do").on_input(Message::To)),
        );
        let mut picture = settings::section().add(settings::item::builder("Cały kadr na rozmytym tle").toggler(form.whole, Message::Whole));
        if !form.whole {
            picture = picture.add(
                settings::item::builder("Widoczna część")
                    .description("góra lub lewa … dół lub prawa")
                    .control(widget::slider(0.0..=100.0, form.anchor, Message::Anchor).step(5.0_f32).width(140.0)),
            );
        }
        page.push(picture).push(button::suggested("Dodaj i pokaż na pulpicie").on_press(Message::Add)).into()
    }

    /// Asks what is behind the address in the form.
    fn look(&mut self) -> Task<Message> {
        let address = self.form.address.trim().to_owned();
        if address.is_empty() || self.form.looking {
            return Task::none();
        }
        self.form.looking = true;
        self.form.error = None;
        self.form.found = None;
        cosmic::task::future(async move { Message::Looked(tool::look(address).await) })
    }

    fn add(&mut self) -> Task<Message> {
        let form = &mut self.form;
        let mut order = vec!["add".to_owned(), "--set".into(), "--title".into(), form.title.trim().to_owned()];
        for (key, value) in [("--from", &form.from), ("--to", &form.to)] {
            if !value.trim().is_empty() {
                order.extend([key.to_owned(), value.trim().to_owned()]);
            }
        }
        order.extend(["--fit".into(), if form.whole { "whole" } else { "fill" }.into()]);
        order.extend(["--anchor".into(), format!("{:.2}", form.anchor / 100.0)]);
        order.push(form.address.trim().to_owned());
        form.error = None;
        let (work, handle) = cosmic::task::stream(tool::import(order)).map(|step| cosmic::Action::App(Message::Progress(step))).abortable();
        form.running = Some(("Zaczynam…".into(), None, handle));
        work
    }
}

fn load() -> Task<Message> {
    cosmic::task::future(async { Message::Loaded(tool::state().await) })
}

fn order(order: Order) -> Task<Message> {
    cosmic::task::future(async move { Message::Done(tool::run(order).await) })
}
