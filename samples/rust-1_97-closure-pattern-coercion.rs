use std::ptr;
use std::marker::PhantomData;

trait Length<T> {}

struct Two;
impl<T> Length<T> for Two {}

struct Array<T, N: Length<T>> {
    values: Vec<T>,
    marker: PhantomData<N>,
}

struct Builder<T, N: Length<T>> {
    array: Array<T, N>,
    position: usize,
}

impl<T, N: Length<T>> Builder<T, N> {
    fn new() -> Self {
        Builder {
            array: Array {
                values: Vec::new(),
                marker: PhantomData,
            },
            position: 0,
        }
    }

    fn iter_position(&mut self) -> (std::slice::IterMut<'_, T>, &mut usize) {
        (self.array.values.iter_mut(), &mut self.position)
    }

    fn finish(self) -> Array<T, N> {
        self.array
    }
}

fn fill<I>(source: I) -> Option<Array<usize, Two>>
where
    I: IntoIterator<Item = usize>,
{
    let mut source = source.into_iter();
    let mut destination: Builder<usize, Two> = Builder::new();

    {
        let (destination_iter, position) = destination.iter_position();
        destination_iter.zip(&mut source).for_each(|(dst, src): (&mut usize, usize)| unsafe {
            ptr::write(dst, src);
            *position += 1usize;
        });

        if *position != 0usize {
            return None;
        }
    }

    Some(destination.finish())
}

fn main() {
    let values: Array<usize, Two> = fill([1, 2]).unwrap();
    assert!(values.values.is_empty());
}
